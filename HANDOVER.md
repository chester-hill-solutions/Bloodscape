# crab-browser — handover and subsystem reference

**Authority update, 2026-11-14:** [MASTER-PLAN.md](MASTER-PLAN.md) is the sole active execution plan. Inventories, measurements and next-action lists below are dated reference snapshots; recheck implementation and current evidence before dispatch.

**What this is.** Everything needed to take this project over: how to run it, what the architecture
actually guarantees, the state of every subsystem **measured rather than recalled**, and the complete
inventory of what is left. It is written for someone who has never opened the repo and for the person who
wrote it — the second reader is the important one, because the things that will bite are the things the
author has stopped noticing.

**How it relates to the other docs**, and which one to trust for what:

| Doc | Authoritative for |
|---|---|
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | *Why* the engine decision and the domain model are what they are |
| [`AGENT-SURFACE.md`](AGENT-SURFACE.md) | The agent **contract**: tiers, tools, safety model, locked decisions |
| [`ROADMAP.md`](ROADMAP.md) | The milestone **narrative** — what happened, in order |
| [`MASTER-PLAN.md`](MASTER-PLAN.md) | Current baseline, active gate and sole ordered execution plan |
| [`PIPELINE.md`](PIPELINE.md) | Pipeline rules and historical slice specifications |
| [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md) | The **register** of boundary findings, open and fixed |
| [`SIGNING.md`](SIGNING.md) | The signing blocker and the entitlement decisions |
| [`FIELD-NOTES.md`](FIELD-NOTES.md) / [`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) | What happened when an outside agent actually drove it over CDP |
| **This file** | The **inventory by area**, the risks, and the operating rules |

Scheduling and current status live in `MASTER-PLAN.md`. Keep this subsystem reference, affected contracts and evidence accurate as work lands; historical measurements here do not override the canonical baseline.

---

## 0. The shape of the thing, in five sentences

It is a macOS browser built on embedded Chromium (CEF), and its **thesis is not the browser**: it is that
a browser should be *drivable by a program you trust* without that program being able to reach the logins
you are signed into. So the agent surface and its authorization boundary were designed into the structure
before the first feature — a deterministic policy engine, per-session capability grants, an append-only
audit log, and a **separate profile and space for the agent, verified isolated in both directions**. The
engine is quarantined behind a seam that a script enforces (`nothing above EngineBridge may import CEF`),
so the most expensive decision stays reversible. The human side is a browser with a sidebar in three
tiers, **spaces as separate instances** (their own tabs *and* their own panes *and* their own profile),
split panes, archive-on-close, session restore. It runs, it is testable, an outside agent has driven it for
an hour against a live authenticated app — and it is **not shippable**, for reasons in §5 and §7.

**What "the best possible browser" means here** — the bar to build against, in priority order:

1. **The agent surface is the reason it exists.** It has to be *useful* (an agent can read a page, click,
   type, and wait) before it is impressive.
2. **The human side must not be the reason you leave.** Ergonomic parity with Chrome on the things muscle
   memory hits in the first five minutes — not feature parity with Chrome overall.
3. **The boundary must be auditable by a stranger.** Every claim about safety should have a test, a
   measurement, or a register entry.
4. **Reversible decisions stay reversible.** The engine seam is the template.

---

## 1. Running it

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

./scripts/check.sh          # engine-seam check + build + tests. THE gate.
./scripts/bundle.sh         # → dist/CrabScape.app (icons, name, re-sign)
open dist/CrabScape.app
```

**What green looks like:** `ALL GATES PASSED`, with the test count printed and cross-checked against the
README by `check.sh` itself (the count is derived by `scripts/test-count.sh`; hand-written counts went
stale once and are now a failing gate). **What red means:** read the gate's own output — each script
explains the class of regression it guards, because a gate whose failure mode is unclear gets bypassed.

Persistence lives in `~/Library/Application Support/crab-browser/` (or `CRAB_SUPPORT_DIR`, below) —
`workspace.json` (delete for a fresh start), `history.json`, `downloads.json`, `settings.json`,
`audit.jsonl`, `chrome_debug.log`, `agent-surface.json`. CEF ignores `SIGTERM`: kill it with
`pkill -9 -f CrabApp`.

### Driving it as an agent

```sh
swift build --product crab-mcp
# an MCP client spawns .build/debug/crab-mcp; it speaks MCP over stdio and finds the browser
# through agent-surface.json (socket path + pid; key reconnection on the pid).
```

```sh
CRAB_AGENT_HTTP=1 open dist/CrabScape.app   # tier 2: loopback port + a token shown ONCE in Settings
CRAB_CDP=1 open dist/CrabScape.app          # DevTools protocol, off by default, UNAUTHENTICATED
CRAB_SUPPORT_DIR=/tmp/crab-verify open dist/CrabScape.app   # run against a throwaway directory
```

**`CRAB_SUPPORT_DIR` relocates everything this app persists** — workspace, history, downloads, settings, the
engine's cache and cookies, the audit log, the socket and `agent-surface.json` — for one launch. It is
deliberately **not a product feature**: nothing in the shipped app sets it. It exists so a *risky* check can
run against a copy instead of the real workspace, which the risk table (§6) promises never to touch — the
schema v3→v4 migration against a real v3 file, a corrupt-file launch, a fresh-state launch, the `.column`
arrangement's rendering. The migration check, concretely:

```sh
mkdir -p /tmp/crab-verify
cp ~/Library/Application\ Support/crab-browser/workspace.json /tmp/crab-verify/
CRAB_SUPPORT_DIR=/tmp/crab-verify open dist/CrabScape.app
```

The value must be an **absolute** path and may not name the real directory. An empty, relative, or
unusable value — one that cannot be created and written — is **refused with a line on stderr**, and the
app falls back to the real directory. That loudness differs from `CRAB_CDP` and `CRAB_AGENT_HTTP` on
purpose. Those are silent by design because their safe state is also their visible state (an off switch
is off); here the safe state and the requested one look identical, so *silently* using the real workspace
while somebody believes they pointed at a scratch copy is how a destructive check runs against the
original. `crab-mcp` resolves the directory the same way (`SupportDirectory`), so a client launched in the
same environment finds the scratch browser.

**It is also the only sound instrument for any check that synthesises input.** A synthesised keystroke goes to
whatever window actually has focus, so on a machine somebody is using it can land in *their* session — which
is exactly what happened once and voided a whole run. Chromium's singleton lock is per-directory, so a
scratch instance runs **alongside** the real one; launch it as
`CRAB_SUPPORT_DIR=<scratch path> dist/CrabScape.app/Contents/MacOS/CrabApp`, drive it, and delete the
directory after. The checks that need this are owed in [`PIPELINE.md`](PIPELINE.md) (S28).

Measured on a live scratch launch, not merely built: everything landed in the scratch directory —
`workspace.json`, `agent.sock`, `agent-surface.json`, `chrome_debug.log`, and Chromium's own user-data
(`cache`, `First Run`, `Local State`…), so the engine's cache root moved too — and the **real** directory's
digest was byte-identical before and after. That is the safety claim, measured rather than argued.

### How to verify anything you do not believe

The project's rule is that a claim names how it was checked. The tools for that:

- **`./scripts/check.sh`** — the seam, the build, and the whole suite. §3 carries the count and the gate
  keeps it honest; it is not repeated here, because a number written in two places is a number that
  drifts, and this repo has already shipped a stale count once.
- **A text-protocol probe**: `.build/debug/crab-mcp` is a thin stdio↔socket proxy, so a few lines of Node
  can send `initialize` / `tools/list` / `tools/call` and read real answers (`FIELD-NOTES-2.md` has a
  working probe).
- **`spike/tools/cdp-drive.mjs`** — dependency-free CDP driver: navigates, distils a page, reads the
  accessibility tree, and **captures a screenshot as an image**. This is the answer to "I cannot see the
  window": the *page* renders its own pixels, so the old "screencapture will not composite here" caveat is
  gone for page content (browser chrome still needs the a11y tree or a screenshot of the window).
- **`spike/tools/wave1-window.sh`** — the window battery, and the answer to "the *application's* window is doing
  something no page probe can see". It launches a throwaway browser (`CRAB_SUPPORT_DIR`), serves its own fixture,
  and measures: `get_distilled_dom` on a real page, whether ⌘1…⌘N select the tab they name (the model is the
  oracle, not pixels), and whether ⌘F opens the find bar (a capture). It sends synthesised input **only** when it
  can prove its own process is frontmost, and says *inconclusive* rather than guessing when the machine will not
  let it. Run it from anywhere in the checkout; `--owed` lists the checks it cannot settle for you, with the
  exact route to each. Takes minutes, and it kills only the browser it started.
- **The audit log** — `audit.jsonl`, one line per tool call, with the **transport**, an argument digest,
  and the outcome. This is where "did the boundary hold when something asked it not to" is answered.
- **The real-click helper** — when the thing under test is an *event handler*, a synthesised click is not a
  click (see §6). `CGEventPost(kCGHIDEventTap, …)`, not `System Events`' `click at`.
- **`osascript … count of windows`** — the cheap check for the window-loss class of bug.

---

## 2. The architecture, and the five invariants

```
EngineBridge   the seam: the domain's view of an engine. No CEF, no product logic.
BaseKit        the domain: spaces, tabs, archive, history, downloads, commands, undo, settings.
UI             design system + the AppKit bridges (menu bar, palette, escape handling).
Features       product surfaces: controller, sidebar, root view, omnibox, settings, history, downloads.
AgentSurface   MCP tools, policy, audit, transports. Only the executables depend on it — it is removable.
CefEngine      the ONLY module that may import the CEF kit.
CrabApp        composition root: the ONE place that picks an engine and wires the surface.
```

Five invariants, each of which is **enforced by something that runs**, not by convention:

1. **The engine seam.** `scripts/check-engine-seam.sh` fails the build if anything above `EngineBridge`
   imports CEF. This is why the whole agent surface landed without touching the engine, and it is the
   reason a WKWebView backend remains a swap rather than a rewrite.
2. **One registry, many surfaces.** Every mutation runs through the command registry, so the menu, the
   palette, the context menu, the keyboard and the *agent* all perform the same operation — which is what
   makes ⌘Z, persistence and the last-pane rule apply to an agent's call exactly as to a person's. Two
   implementations of one action drift; the drift is invisible until someone uses the wrong one.
3. **`AgentSurface` is a leaf.** Nothing depends on it, and it depends on `EngineBridge`+`BaseKit` only.
   The seams that let it act (`AgentActionPerforming`), read a page (`AgentPageReading`), wait
   (`AgentNavigationObserving`) and announce changes (`AgentEventReporting`) are all declared in `BaseKit`
   and *conformed to* by the composition root. This is what makes the surface removable and the agent
   code testable without a browser.
4. **No content reaches `PolicyRequest`.** The decision input type has no field that can hold page text, so
   a decision cannot be influenced by what the agent just read, and a test reflects over the type to keep
   it that way.
5. **Provenance on every tool result.** `appState` vs `pageContent`, computed from the worst field present.
   Page-authored values are labelled at the envelope, because that is the last place the distinction
   survives to a model.

---

## 3. State, measured

Repo: 54 commits, 81 source files (~22.0k lines), 70 test files, **904 tests green** (`check.sh`), **22 MCP
tools served of 43 declared**, **9 event types**. Measured at HEAD; at the end of Wave 2 (§8) this read
40 commits / 78 files / 63 test files / 843 tests. The test figure is kept honest by `check.sh`, which
compares README's stated count against the count derived from the sources.

| Subsystem | State | How it is known |
|---|---|---|
| Browser core | Sidebar (3 tiers), omnibox, *n* panes, split view (a row or a column, per space), pane focus (⌥⌘↑/↓), **spaces as instances**, per-pane width, archive-on-close, session restore, history, downloads, settings | Used; controller tests; the workspace on disk |
| Navigation | URL-vs-search resolution (engine setting), back/forward/reload/force-reload/stop, zoom, per-pane width | `OmniboxTests`, controller tests |
| Content blocking | Bundled host list + user hosts + exceptions; every block reported in the status bar; fail-closed on decode | `FilterListTests`, `FilterListAdversarialTests` |
| Agent surface | **69 tools served** of 69 declared; tier 1 (unix socket `0600`, stdio) + tier 2 (loopback, token, sessions, rate limit, kill switch, no CORS) | End-to-end tests over **real sockets**; `LoopbackHTTPTransportTests` |
| Boundary | Deterministic L0 policy, per-session grants, append-only L4 audit, provenance, **agent profile/space isolation**, and **history scoped by profile** | `PolicyEngineTests`, `AgentScope*Tests`, `HistoryScopingTests`; SR-1/2/7/9 fixed |
| Events | Delivered to every connected session — `GET /mcp` SSE or the tier-1 socket — 8 notifications, routed by the session's profile | `AgentEvent*Tests`; real-socket stream and channel tests |
| Blocking wait | `wait_for_navigation` — evidence, not a boolean; still useful for waiting inside one call now that stdio sessions receive events | `AgentNavigationWaitTests` |
| DevTools | CDP **off** by default, opt-in, ephemeral port read from CEF's own file | Playwright/Puppeteer connected; `CDPOptInTests` |
| Bundle | `dist/CrabScape.app`, own bundle id, icon, **ad-hoc signed only** | `./scripts/bundle.sh` |

---

## 4. The complete inventory, by area

Read this as the specification of "best possible browser": `Now` is what exists, `Missing` is the gap, and
`Needs` is what actually has to be built or decided. Items marked **[kit]** are limited by what the vendored
`CefSwift 0.1.0` exposes — verified in `.build/checkouts`, not assumed.

### A. Navigation and the omnibox

- **Now:** URL-vs-search resolution with a search-engine setting; Enter navigates the active tab; ⌘L and a
  click select the whole address; Escape and click-away restore the real address; back/forward/reload/
  force-reload/stop; zoom in/out/actual; a lock/globe trust indicator; per-pane fixed viewports.
- **Suggestions (2026-11-10):** a suggestion dropdown under the address bar ranks the person's open tabs
  and their own history through the same `BrowserQuickSearch` ranking the ⌘K palette uses
  (`Omnibox.suggest`, `BrowserController.omniboxSuggestions`/`chooseOmniboxSuggestion`). Arrow keys move
  the highlight, Enter commits it, and an already-open tab is switched to rather than duplicated.
  Incognito offers open tabs but never durable history. Tests: `OmniboxSuggestionTests`,
  `OmniboxTests.testSuggest*`.
- **Error page (2026-11-10):** a failed load now replaces the pane with a designed surface
  (`ErrorPageView` + `BaseKit.LoadFailureCopy`) — readable headline, the address, a secondary engine
  code, **Try Again** and **Go Back** — instead of CEF's raw display and a corner banner. Copy and
  classification are unit-tested (`LoadFailureCopyTests`).
- **Missing:** per-**host** zoom persistence (zoom is per-tab and dies with the tab); HTTPS-upgrade and
  mixed-content messaging; `mailto:`/`tel:` handoff to the OS; **default-browser registration**
  (`CFBundleURLTypes` + `LSSetDefaultHandlerForURLScheme`); "open in…"; paste-and-go trimming; search
  engine installation from the page.
- **Bookmarks (2026-11-10):** a real store and panel (see §F), included in the omnibox and palette
  suggestions with their own row kind, so a saved page is reachable by typing its name even after the
  tab is gone.
- **Needs:** a zoom store keyed by host, exchange-mediated search suggestions, the `list_bookmarks` /
  `add_bookmark` agent tools, and a decision about the default-browser role.
- **Bar:** a Chrome user should be able to type three characters of a site they visited yesterday and get
  there.

### B. Tabs, sidebar and spaces

**Pane focus and equalization (2026-10-26):** the separate `dist/CrabScape-Focus.app` preview adds
temporary focus by header double-click or pane menu, with Escape/Restore Layout returning the
configured arrangement. Equalize Panes balances existing groups as one undoable edit. Native hosts,
live documents and unfinished fields remain mounted; hidden panes reject person input. Focus follows
explicit pane selection, ends on a space change or collapse to one pane, and is not persisted.
All 1,448 tests and packaged layout/focus/cooperation/quit/restart checks pass. Evidence and limitations are recorded in
[pane focus](.plan/pane-focus.md); physical interaction checks are currently blocked by the locked Mac.
The successful final exits do not resolve the separately reproduced intermittent delay inside
`cef_shutdown`, also present with focus off: [shutdown evidence](.plan/cef-shutdown-latency.md).

**Cursor polish (2026-10-26):** `dist/CrabScape-Cursors.app` adds whole pane-header dragging with
click-only dots/close/agent buttons, bounded native drag/resize cursor ownership, divider highlights
and a distinct labeled agent last-action target. Actual compact/wide header/menu checks and live
forms pass, along with 1,427 tests. See [cursor feedback](.plan/cursor-feedback.md) for evidence.
The person's existing app/profile were left untouched.

**Completed milestone (2026-10-26):** [pane workspace](.plan/pane-workspace.md) adds pane movement,
drag-to-split, mixed split directions, undo and saved nested layouts. All 1,411 tests, packaged
layout/cooperation restarts and native drag/input checks pass. The signed local preview is
`dist/CrabScape-Panes.app`; the usual app is unchanged. Its checklist records evidence; unrelated
gaps below remain the historical inventory.

- **Now:** sidebar in three tiers (favourites/pinned/unpinned); spaces owning their own tabs *and* panes
  *and* profile; per-pane width; nested side-by-side and stacked groups, each with its own direction
  and proportion. Pane and sidebar handles support edge placement and center swaps within the
  current space/window. Persistent native anchors work over Chromium without intercepting page
  input. Dividers preserve recursive 160 pt leaf minimums; moves, local rotation and resizing are
  undoable. Schema 6 restores the exact tree and migrates older flat layouts; archive ("close ≠ quit")
  with ⌘Z; space switcher;
  ⌘W; **⌃⇥/⌃⇧⇥**; pane focus (**⌥⌘↑/↓**) that moves the model's active pane; a tab's **right-click
  menu** carrying the four pane verbs the model can express (duplicate the tab, toggle the split
  orientation, close this split pane, cycle its width) alongside the tab verbs — each acting on the
  *row that was clicked* rather than on the active pane, and each taking its enablement and its reason
  from the same `Command.unavailableReason(in:)` the ⌘K palette shows, so the two surfaces cannot
  disagree about whether an item exists; new tab
  focuses the address bar; pin/unpin; move to favourites.
- **Missing:** cross-window pane dragging and file drops; **folders** (the commands exist, the concept
  does not); tab search (⌘⇧A); "close others"/"close to the right"; an **audible
  indicator** (**[kit]** there is no "is playing" signal, so it is not buildable — mute is, and landed);
  space rename / reorder / manage /
  **theming** (`SpaceTheme` exists in the model and nothing uses it); sidebar width/position; tab previews
  on hover; a visual "this tab is loading" beyond the button glyph.
- **Catalogue history:** the old `cmd.expandSplitPane` and `cmd.separateFromSplit` placeholders were
  removed because their proposed model mutations violated the open-tab/pane invariant. Temporary
  focus now uses `cmd.togglePaneFocus`: it changes presentation while retaining every configured
  pane and browser. `cmd.equalizePanes` edits only placement proportions through the existing Undo
  path. No placeholder was revived and no hidden tab was removed from the workspace model.
- **Needs:** model work for folders; undoable reorder edits; a theming surface; a tab-search overlay
  (the palette's plumbing already searches tabs).
- **Bar:** the sidebar should be *better than a tab strip* — or it is just an
  unfamiliar tab strip.

### C. Windows

- **Now:** **one window.** The model carries `windows: [Window]` and `BrowserController` is already
  per-window; `cmd.newWindow` (⌘N) and `cmd.closeWindow` are advertised and **disabled**. Whole-window
  full screen is implemented again (⌃⌘F), bound to the controller's own window (see §6).
- **Missing:** multi-window; incognito window; a "Little"/peek window; tab tear-off between windows;
  per-window persistence and frame restore; a Window menu.
- **Needs:** a composition root per window (mostly mechanical now).

### D. Find, and interacting with the page

- **Now:** find in page — ⌘F / ⌘G / ⇧⌘G over `EngineTab.find`, with **no match count**, because the kit
  exposes no result callback and a fabricated "2 of 7" would be worse than none. Dismissal is a
  best-effort empty search: the kit exposes no `StopFinding`, so whether the highlight clears is not
  observable at the seam. Right-click still uses CEF's **default** context menu (link actions included),
  unmodified.
- **Missing:** a context-menu **policy** (our own menu: Open in new tab, Copy link, Search selection, Mute
  tab, Inspect); selection-driven actions; "Copy link"; view-source wiring (`view-source:` is in the known
  scheme list — unverified end to end); print **[kit]** absent; Save Page As **[kit]** no page-save API
  (would need a resource download path).
- **Needs:** a context-menu decision — and a live check of the find bar. Its focus path and the
  highlight-clearing on dismissal are compile-verified and model-tested but **no window was launched to
  confirm them**, which is the first item in §8 for exactly that reason.

### E. Media

- **Now:** tab **mute** — `cmd.muteTab` over `EngineTab.isMuted`/`setMuted`, with a context-menu row.
  Engine state only, never mirrored into the model, because the model cannot keep that promise.
- **Missing:** **site** mute; an **audio indicator** and **auto-mute** (**[kit]** no "is playing" signal
  and `cef_audio_handler_t` is not surfaced — **not buildable**; the `is_audible` payload field was
  therefore *removed* rather than reported as a permanent `false`); video **fullscreen with two scopes**
  and **Picture-in-Picture** (both planned in `ROADMAP.md` §M6 — and **[kit]**
  `browser(_:didChangeFullscreen:)` exists, so *page* fullscreen is reachable **without** whole-window
  fullscreen); media keys / Now Playing integration; camera and microphone **permission prompts** (the
  plumbing exists, the UI does not); screen sharing.
- **Needs:** permission UI first — it gates camera/mic/geolocation and is a trust surface an agent-facing
  browser cannot skip.

### F. Data

- **Now:** history (store, search, view), downloads (store, view, destination policy, unique naming, real
  1 MB download verified), session restore, archive (stored), workspace JSON (schema v4, hand-written
  `Codable`, migrations).
- **History's recording rule — stated, because it was documented wrongly.** A visit is recorded on every
  **settled tick** of a tab, deduped **per tab** by URL. That is deliberate: a settled tab reports further
  state changes (title, favicon, progress) and none of those is a visit, while the same address reached in a
  *different* tab is a real second visit. The consequence worth knowing: a redirect whose intermediate hop
  reports its own settled state with a **distinct URL** leaves **its own row**, so one navigation can appear
  twice. The engine never reports that a redirect is in progress, so this is recorded rather than hidden. The
  comment in `recordVisit` used to claim the opposite — *"records where it landed rather than every hop"* —
  which the code never did; both the rule and this consequence are pinned by `HistoryScopingTests`.
- **Bookmarks (2026-11-10):** a first-class store, distinct from the Favourites sidebar tier — `Bookmark`
  + `BookmarkStore` in `BaseKit/Bookmarks.swift` (JSON on `bookmarks.json`, newest-first, de-duplicated
  by URL, profile-attributed and remapped across launches exactly as history is). The person saves the
  active page with **⌘D** or the address-bar star (`BrowserController.toggleBookmarkForActiveTab`), the
  **Bookmarks** panel searches and opens them (`BookmarksView`), and they are a suggestion source for
  both the omnibox and the ⌘K palette. Tests: `BookmarkStoreTests`, `BookmarkControllerTests`.
- **Missing:** the agent tools `list_bookmarks`/`add_bookmark` from the contract (the store is ready and
  profile-scoped, but the tool descriptors and their policy/audit tests are not built); **archive view**
  and clear-archive (archive is stored and has no surface); history delete/clear/per-entry; downloads
  pause/resume/cancel/reveal/open and a searchable list; "recently closed"; **clear browsing data**
  (cache, cookies, storage); data export/import.
- **Needs:** the two bookmark tool descriptors; a Library surface (see §5 — the item kinds exist and
  nothing creates them); deletion flows with undo where it matters.

### G. Identity

- **Now:** profiles in the model and in the engine; an **agent profile** (in-memory/incognito)
  created at launch; per-session agent spaces (lazy, named after the client) in that profile, plus
  the window's shared agent space as the context-less fallback; a profile per space; profile identity
  re-pointed **by name** across launches; agent isolation **measured both ways** (no shared
  `localStorage`, nothing on disk).
- **Missing:** profile switcher / create / rename / delete UI; incognito windows; per-profile settings and
  storage management; **passwords, autofill, passkeys** (all blocked on a real signing identity — the
  Keychain is unusable unsigned, which is also why the tier-2 token is in-memory); **permission prompts**
  and per-site permission memory.
- **Needs:** signing (blocker #1) before anything keychain-shaped; a permission surface; a decision on
  a capability narrower than `read:sidebar` for history — SR-9 scoped it by profile, but the capability is
  still broader than the one piece of data it guards.

### H. Privacy and content blocking

- **Now:** bundled host blocklist + user hosts + exceptions, with a settings editor; every block reported;
  fail-closed on bad input; adversarial tests.
- **Missing:** a per-tab blocking **counter/UI**; third-party cookie policy; storage/cookie clearing;
  fingerprinting protection; HTTPS-only mode; secure-DNS (DoH) choice; per-site shields; a "this broke the
  page" report path with an automatic exception; filter-list import/update; the *agent's* interactions with
  all of the above (does an agent-driven navigation get blocked the same way? it does — and it is reported
  as an event, which is the right shape).
- **Bar:** blocking that reports what it did is already better than most; the gap is control and repair.

### I. Extensions, userscripts and DevTools

- **Now:** CDP opt-in (Playwright and Puppeteer connect), `toggleDevTools`, `remoteDebuggingEnabled` setting.
- **Missing:** **extensions** — and the spike has now answered the question this line used to ask. **CEF's
  extension API is absent from the pinned distribution itself** (`cef_extension.h` does not exist;
  `cef_request_context_capi.h` has no `load_extension`; `ccef_symbols.h` resolves no extension symbol), so
  there is no wrapper to add because there is no C API to wrap. The only lever is the raw
  `--load-extension` switch — **untested** — and our tabs are Alloy-embedded, which CEF's own docs call
  extension-less. Also missing: **Boosts** (per-site CSS/JS — no `Boost` type exists at all, so this starts
  at the model); a Developer settings pane; view-source; userscript management; an extensions/permissions
  manager.
- **Runnable, and its prerequisite is now known — but it cannot decide anything yet.** The app hands its whole
  `argv` to `cef_initialize` unfiltered and never sets `command_line_args_disabled`, so
  `open dist/CrabScape.app --args --load-extension=<dir>` needs **no code change**; and `strings` on the shipped
  framework finds both `load-extension` and `ChromeExtensionSystem::InitForRegularProfile`, so the lever exists
  in this exact binary even though the C headers do not. What it cannot do is *decide*: our tabs are
  Alloy-embedded and CEF's own docs call Alloy extension-less, so a null result would not distinguish "the
  switch was dropped" from "Alloy cannot host extensions". **Do not check `chrome://extensions`** — Alloy has no
  `chrome://` internals, so that check reports a false negative on its own. Until there is a check that can tell
  those apart, extensions are **not promised** — and the engine decision still does **not** reopen on this
  finding alone: CDP is the reason that actually shipped, and `WKWebView` cannot provide it.

### J. Settings, chrome and polish

- **Now:** a settings overlay (general/search/privacy/downloads/agent/advanced/about), a ⌘K palette that
  searches commands **and** tabs **and** history, a menu bar generated from the registry, status-bar
  notes, and **unimplemented commands drawn disabled rather than hidden** (a deliberate honesty choice).
- **Now (added this wave):** `essentialKeyboardShortcuts` — a cheat-sheet **generated from the catalogue**,
  so it cannot advertise a key that does nothing — and `toggleToolbar`.
- **Now (added this wave):** a **shortcut dispatcher** that sees a key press *above* AppKit's dispatch and
  claims the chord only when it is advertised, available right now, and carries a command modifier, so a
  browser shortcut is no longer *also* delivered to the page. AppKit hands a modifier-bearing menu key
  equivalent to the key window's view hierarchy (the pane's windowed CEF view) before the menu bar, so
  ⌥⌘↓ moved the focused pane **and** the page's own `keydown` fired; claiming it above that dispatch removes
  the second effect. Everything unclaimed still reaches the page — a plain arrow, a letter, a ⌘-chord the
  app does not own, and any chord whose command the menu would draw disabled. A **modifier-less** binding
  (Escape) is deliberately left to the menu bar: AppKit only routes modifier-bearing events through the path
  that reaches the page, so claiming it here would race the monitors that already handle it to fix a bug
  that does not exist on that path.
- **Now (added this wave):** an **editing chord stands aside, as a requirement rather than a special case.**
  ⌘Z and ⇧⌘Z require `noEditableTextFocus`, and `BrowserController` now reports that value for real — the
  first responder being an `NSTextView`, which is what a focused text field installs — so a focused address
  bar, find bar or palette field keeps its own undo. A page's own text input lives inside CEF's view and is
  *not* a field editor, so ⌘Z with a page focused still reaches the app; that split is the intent, not a
  loophole. The dispatcher needed no new code: "the command is unavailable" was already its rule for letting
  a key through. **Unverified:** the unit tests pin the decision, but no check on an idle machine or a
  scratch instance yet shows a claimed chord stopping at the app, unclaimed keys still arriving, or ⌘Z in
  the address bar undoing the typing with the tab count unchanged — see the owed row in [`PIPELINE.md`](PIPELINE.md).
- **Missing:** settings search; per-setting help; appearance/theme; an About panel with versions;
  reset-to-defaults; a first-run experience (there is none — the app opens with one blank tab).
- **Bar:** the palette is the single best surface in the app; the generated cheat-sheet now covers what the
  menu bar does, and a first-run tour is the gap that remains.

### K. Accessibility and localization

- **Now:** **nothing explicit.** Pages are Chromium's, so page accessibility is inherited; *our own
  chrome* — sidebar, omnibox, palette, settings — has never been audited.
- **Missing:** VoiceOver labels and reading order for our chrome; full keyboard-only operation of our
  chrome; Dynamic Type / larger text; Reduce Motion and high-contrast respect; **localization** (there is
  not a single `.strings` or `.xcstrings` file, and no RTL consideration).
- **Needs:** an audit of our own UI with VoiceOver, and localization scaffolding *before* the string count
  grows. An agent-driving browser also has a correctness reason to care: an agent that cannot address the
  chrome cannot help a person who cannot see it.

### L. Performance and stability

- **Now:** **unmeasured, and unlogged.** There is no `os_log`/`OSLog`/`Logger` in the codebase, no metrics,
  no crash reporting. The only diagnostics are `chrome_debug.log` and the status bar.
- **Missing:** startup-time and memory **measurements** (the repo's own ethos: measure before claiming);
  background-tab throttling; site-per-process isolation (`cef_settings`); a GPU/software-rendering choice;
  renderer-crash handling (`browser(_:renderProcessDidTerminate:)` exists — is it wired? check); a
  network-service-crash story (one was observed); a memory budget and a way to see it.
- **Needs:** a measurement harness **first** — three numbers (cold start, idle memory, memory per tab) turn
  every later performance argument into a fact.

### M. Distribution

- **Now:** `dist/CrabScape.app` with a real bundle id (`com.chesterhillsolutions.crabscape`), icon, and an
  **ad-hoc signature**; App Sandbox decided **off**; no hardened runtime; no notarization; no
  updates; CEF vendored through SwiftPM.
- **Missing:** the **certificate** (blocker #1 — `SIGNING.md` has the two-minute step and the long tail);
  hardened runtime + notarization; DMG/PKG; Homebrew cask; **Sparkle**-style updates; crash reporting
  (opt-in, and a policy for it); versioning and release notes; a **LICENSE** (there is none) and a
  privacy statement (the agent surface makes this more than boilerplate); release/rollback process.
- **Needs:** ordering — certificate, then entitlements, then notarization, then updates. Every downstream
  item depends on the first.

### N. The agent surface (the differentiator)

- **Pane workspace update (2026-10-26):** `list_windows`, `get_active_context` and `list_spaces` add
  bounded `pane_layout` trees as read-only app metadata. Split fractions are authoritative; older
  `arrangement` and legacy `share` fields remain for compatibility. No acting grant is added.
- **Now:** 69 tools served of 69 declared (12 read-only + 38 acting + 3 cooperation + 12 page-action + 3 person-turn + 1 feedback), including `get_distilled_dom`,
  `get_element_handles`, `click`, `type_text` and `wait_for_navigation`, the L0
  policy engine, per-session grants, the L4 audit log, provenance, tier-1 stdio and tier-2 loopback, the
  event channel (**8 events** — §5's vocabulary is now complete — routed per session by profile, delivered
  over whichever transport the session connected on), CDP opt-in, and profile
  isolation that has been **measured**. A security review exists with its findings on record.
- **Product feedback (2026-11-10):** `send_feedback` is the first verb whose subject is *us*, not the
  page — an agent reports friction in the MCP surface, a tool that behaved unexpectedly, or a browser
  improvement. Mapped to `ask:user` (the same reach as `report_activity`) and stored locally in
  `agent-feedback.json`; `AgentFeedback` has **no field for page content** by construction (no URL,
  title, selection or DOM — only the agent's words, a closed area/severity vocabulary, an optional
  tool/suggestion, and build/OS context when requested). The person reads it in **Agent → View Agent
  Feedback** and can copy reports out; nothing is sent over the network. Tests: `AgentFeedbackTests`,
  `FeedbackToolTests`, `AgentFeedbackControllerTests`.

- **Now (added in Wave 4):** the payloads that already describe pane structure — `list_windows`,
  `get_active_context`, `list_spaces` — now also carry the space's `arrangement` (`row` / `column`) and every
  pane's `share`, so an agent can tell a stacked split from a side-by-side one and read the proportions
  without a new tool. Additive, and all of it `appState`: a pane's id is a slot *we* made and its `share` is
  a proportion *we* divided, so neither raises any payload's label. A `share` of `nil` means "divide
  equally" and is encoded as an **absent key**, never `0.0`, which would report an untouched pane as dragged
  to nothing. **Measured on a live socket** rather than only in the projection: all three payloads carry
  `arrangement` and each pane's `share` over a running instance, and a pane that has never been dragged reports
  **no `share` key at all** rather than `0.0` — the encoding this row promises, seen on the wire. (Read-only
  reads; the payloads' page-authored fields were never read into the verification.)
- **Landed in Wave 2:** `get_distilled_dom` (title, lang, headings, links); **`get_element_handles`** — the
  page's addressable elements with role + text + box, addressed by attributes the script writes **into the
  DOM**, so a stale handle is detected by *absence* rather than by bookkeeping on our side; and the **acting
  half of §10 step 5** — `click` and `type_text`, which send *real* input through Chromium's own pipeline
  (which is why a page sees `isTrusted === true`, and why the script fallback was refused). A separate
  `get_accessibility_tree` is deliberately **not** built: CEF's AX tree is unreachable, so it would be a second
  DOM-derived element list under a different name.
- **The event vocabulary is complete (W9).** `title_changed` and `download_started` — the last two §5 deferred —
  landed with the surfaces that give them meaning: a browser that renders titles, and one that shows a download.
  Both are reachable through the same seam the rest of the vocabulary uses. `title_changed` is a state change
  the controller already receives: CEF's `didChangeTitle` reaches `engineTab(_:didUpdate:)`, and the event fires
  on the edge where the title differs from the last one seen (so a repeated progress tick is not a "change").
  `download_started` fires once from the kit's own download handler — `engineTab(_:decideDownload:)`, which the
  product already implements to choose a destination — rather than from a progress callback that fires
  repeatedly, so "started" is the edge. Both carry `pageContent` provenance, chosen deliberately: a title is
  whatever the page wrote into `<title>`, and a download carries the page-chosen source URL plus a file name
  derived from its `Content-Disposition` — the attacker-controlled value `DownloadDestination` exists to sanitise.
- **Measured, live** — §8 item 1 is closed for this family. `click` on a handle makes the page's own handler
  report **`isTrusted === true`**; a **stale** handle after a navigation is refused with a typed error and no
  coordinate is guessed; `get_distilled_dom` returns the fixture's title, lang, headings and links; and a
  `display:none` element is **absent** from the handle list (the positive-area rule).
- **The acting verbs refuse a page that is not displayed** (`AgentPageActionError.notDisplayed`). CEF delivers
  synthetic input only to a web view it is *presenting*, so input to a tab in another space — or to a
  **background tab inside a displayed pane** — is dropped by the renderer. Before this check the call returned
  **success anyway** (a handle, a role, a point) while nothing arrived, which is the silent-lie class this
  project keeps deleting. The remedy named in the error is that *the person* brings the space forward, because
  the session deliberately has no verb that takes their focus. **Reads are exempt on purpose** — they work on
  non-displayed tabs, measured in the same session that found the bug.
- **A restored tab has no live browser until its space is displayed.** After a relaunch `list_tabs` lists the
  tab but every call against it fails with `noBrowser`; the browser is created when a tab is *shown*, not when
  it is decoded from the workspace. So the two refusals are ordered and both honest: `noBrowser` (nothing has
  ever displayed it) precedes `notDisplayed` (it has a browser and its pane is not showing). `noBrowser`'s
  advice is true — navigating a browserless tab does create one.
- **`type_text` did not type, so it was declared but not served.** (This is the state before the landing
  below, kept because the landing was built on it.) Its key events never reach the
  renderer: the page observes **no key event at all** — not on the target field, not on the document, not even
  untrusted — while a synthetic mouse click in the same session produces a trusted one. Four hypotheses were
  eliminated against a running browser: the event type (`RAWKEYDOWN` and `KEYDOWN` both fail), the payload (a
  key-down carrying its character changes nothing), DOM focus (`activeElement` *was* the target field), and the
  app being off-key (the window was confirmed frontmost).
  The sequence in the code was corrected to
  `KEYDOWN → CHAR → KEYUP` with the character on the key-down, because that is closer to the kit's own working
  path than what it replaced — but it was **unverified**, so the verb was withheld from `tools/list`
  (`ToolCatalog.unimplemented`) rather than reporting *"Typed N characters"* for an action the page never saw.
  Non-ASCII and IME composition remain documented limits regardless. Separately, `sendClick` now takes the
  window's **first responder** — a real behavioural change inside the window that nobody has watched yet.
- **A fifth attempt at `type_text`, and the correction it produced.** Re-tested on a scratch instance with the
  agent's own `click` focusing the fixture's text input: the page reported `activeElement=text-field` — its own
  word that the element *was* focused — and `type_text` still delivered **nothing**. No `keydown` on the field,
  none on the document, no value, while the verb answered *"Typed 5 characters."* So the hint this file and
  `PIPELINE.md` carried — *it is a focus problem; try the agent's own click first* — was **wrong**, and was
  written down before it was tested. What it conflated: an **OS-level keystroke** does reach this renderer once
  the view is first responder (measured), while CEF's **programmatic `sendKeyEvent`** does not. Two paths, and
  the fault is in the second: read that call against CEF's own requirements (host focus via `SetFocus`, and the
  struct's `windows_key_code` / `native_key_code` / `unmodified_text` / `text`) before reaching for CDP.
- **And the read found it: one field, left deliberately unset.** Comparing our event construction against the
  kit's **own working key path** (`CefSwiftUI`'s `makeKeyEvent(_:)`, the one a real keystroke uses) field by
  field, for a printable character the two agree on everything except one thing:
  `e.native_key_code = Int32(event.keyCode)` — which the working path always sets, and which this seam does not
  carry at all (`EngineKeyEvent` has `kind`, `character`, `keyCode`, `modifiers`; the doc comment argument for
  leaving it `0` is that *"a synthetic one would be a guess with nothing behind it"*). `windows_key_code` was
  **checked rather than assumed**: our hand-rolled map returns `uppercased.unicodeScalars.first.value`, and the
  kit's returns exactly that for letters and digits, so the two are identical where it matters. The event
  *sequence* is identical too (key-down then char, the same two phases the working path sends). So the next
  slice is narrow and testable: carry a native key code in the seam and set it. A by-product worth fixing in the
  same pass — our map returns `0` for Return, Tab and the arrows, where the kit has a table, so `type_text` could
  never send those meaningfully either.
- **Attempt four, and it retires the whole *contents* family.** Both changes above are now in the tree: the seam
  carries `nativeKeyCode`, the engine sets it, and the controller derives it from Apple's `kVK_ANSI_*` constants
  (with the special-key DOM codes mirrored from the kit's own table). Re-measured on a scratch instance — field
  focused by the app's own click, `type_text` answering *"Typed 5 characters"* — the page still saw **nothing**.
  So our key event now matches the kit's working construction **field for field** (`is_system_key` and
  `focus_on_editable_field` are left `0` by both), and six hypotheses about the event's *contents* are retired
  together. What remains is the **path**: the only key injection this dependency demonstrably exercises is the
  OSR host view's (`CefSwiftUI`'s `osrBrowser?.sendKeyEvent`), while this app runs a **windowed** browser. CEF's
  vendored header does **not** restrict `SendKeyEvent` to off-screen rendering, so that is a standing suspect and
  not an established fact — checked, not assumed. The route worth testing follows from something already
  measured: an **OS-level keystroke does reach this renderer** once the view is first responder, so delivering a
  synthesised `NSEvent` to the host view is the next thing to try — in-process, not global synthetic input.
- **The landing: it was the route, and the six hypotheses are now explained rather than merely exhausted.**
  `sendKey` builds an `NSEvent` from the seam values and hands it to `window.sendEvent(_:)` — the window's own
  delivery to its first responder, which *is* the path a real keystroke from the window server takes. CEF's
  `SendKeyEvent` is gone from the tree, and the seam's separate `.char` phase is deleted because AppKit has no
  character event: the key-down carries its text and AppKit derives the rest. **Measured on a scratch instance,
  through the agent surface, with the app's own `click` and the app's own keys — the fixture page's own
  instrumentation, verbatim:**
  ```
  type-result:  value=hello
  keys-result:  keydown key=h trusted | keypress key=h trusted | beforeinput trusted | input trusted
                | keyup key=Unidentified trusted | keydown key=e trusted | ... (all five characters)
  doc-keys:     keydown key=h target=text-field | keypress key=h target=text-field | ...
  ```
  That is the full sequence a real keystroke produces, every event trusted, landing on the right element: the
  `value=hello` is the outcome, the sequence is the evidence that it is real input rather than a script. **Why
  the six contents hypotheses died together and the route is what mattered:** the event's *contents* were already
  identical to the kit's own working construction, field for field, and `SendKeyEvent` still delivered nothing
  to this **windowed** browser; delivering the same keystroke as an `NSEvent` types. The platform key code added
  in attempt four is **required** by this path — an `NSEvent` has no DOM code — but carrying it alone changed
  nothing, and that is exactly how the route was isolated: the field was present and the delivery was still
  absent. The now-dead DOM key code (`EngineKeyEvent.keyCode`, the character-derived `windows_key_code`) was
  then **deleted** — no backend read it, because the delivered event has no slot for it and Chromium derives the
  DOM key from the platform code. `type_text` is served (`ToolCatalog.unimplemented` is empty), and `sendKey`'s
  construction is pinned by unit tests in `CefEngineTests`; the delivery itself is the live measurement above.
  One imperfection is recorded rather than hidden, as its own owed row in [`PIPELINE.md`](PIPELINE.md): the
  fixture's `keyup key=Unidentified` — ours arrives with no character on the key-up because the seam sends an
  empty `character` for `.keyUp`, where a real browser reports the character there.
- **Missing and required, in order of what makes it *useful*:**
  - **L1/L2 detection** (plan/execute separation, local injection classifiers) and the **eval harness in
    CI** with the rule that every payload that ever works becomes a permanent test — **and L3 confirmation
    before anything irreversible** (`execute_javascript`, file downloads).
  - The **grant approval UX**: today the grant is minted, never *asked for*. §6 says a user approves what a
    session may do; no surface does that yet.
  - **Multiple agents.** Tier 1 accepts **one client at a time** (a second is refused), and tier 2 caps at 4
    sessions — but nothing names them, so the audit log can attribute a call to a *transport* and not to a
    *client*. For "multi-party" to mean anything, sessions need identity and the UI needs an activity feed.
  - **AppleScript parity** (§10 step 9) — landed first slice (read model + `open URL`); handler in Sources/Features/AppleScriptBridge.swift, sdef + plist keys via bundle.sh, acting goes through the person's code path (openTab), not agent policy.
- **Needs:** the read family first (it is the visible value), then acting, then the detection layers.

---

## 5. Findings from writing this plan

Things that were **not** recorded anywhere before, found by enumerating rather than remembering:

1. **History scoping — closed, and it was a boundary gap rather than a feature gap.** `recordVisit`
   recorded every settled load regardless of which profile the tab belonged to, and `search_history`
   read the store with **no filter**, so an agent could enumerate the person's browsing and the agent's
   own browsing landed in the history the person reads. §6 forbids the agent *reaching the user's
   profile*, and SR-1/2/7 had closed exactly this class of gap for tabs — history was missed because a
   visit is not a property of any tab, so there was nothing to scope by. **Fixed as SR-9**: an incognito
   profile writes nothing, a visit carries the profile that made it, `search_history` reads only the
   session's own, and unattributed legacy rows are visible to nobody. The asymmetry is deliberate — the
   person sees every recorded visit, a session sees only its own.
2. **Every dead shortcut is gone.** Six advertised keys did nothing (⌘F/⌘G/⇧⌘G, ⌘N, ⌘S, ⌘P) — found by
   enumerating the catalogue against `perform` rather than by using the app. All six now either work or
   were released, and the guard test expects an **empty** set, so a new dead key fails it. Two of them —
   save and print — are **[kit]** absent, so their commands can only ever be drawn disabled.
3. **Easels and documents have no creation path.** `SidebarItemContent` has the cases and the sidebar can
   render them, but `cmd.newEasel`/`cmd.newNote` are unimplemented and nothing else constructs one — so the
   Library is an empty room with furniture in it.
4. **Nothing is logged and nothing is measured.** No `Logger`, no metrics, no crash reporting — so the
   first performance or stability claim anyone makes will be a guess, and guesses are what this repo
   normally refuses to write down.
5. **`is_audible` was reported to agents as fact while nothing could populate it** (the kit exposes mute
   but no "is playing" signal). **Removed from the payload**, with the model slot kept and the reasoning
   written at `TabContent.isAudible`. The test now asserts the field's *absence*, so re-adding it fails
   rather than shipping — and mute, which the kit *does* expose, landed in its place.
6. **There is no LICENSE file**, and no privacy statement — which matters more than usual for a browser
   whose selling point is that a program can drive it.
7. **One agent client at a time** on the tier-1 socket, with no client identity in the audit log.
8. **Suggestion surfaces are still local-only.** The omnibox now ranks the person's open tabs and
   their own history (2026-11-10), but there are no server-side search suggestions and no
   bookmarks source yet — the next daily-driver slice.
9. **CEF's version has no drift signal.** Pinning it means owning security patches; there is no way today
   to see how far behind we are or when to rebase.
10. **Extensions were an advertised reason for choosing CEF, and the pinned CEF cannot do them at all.**
    Found by the Wave 2 spike. The API is not merely unwrapped — `cef_extension.h` is absent from the
    distribution and `ccef_symbols.h` resolves no extension symbol, so there is nothing to wrap. This does
    **not** reopen the engine decision (CDP is the reason that actually shipped, and `WKWebView` cannot
    provide it), but it does mean the docs were wrong in three places, which is why `ARCHITECTURE.md` §1 now
    carries a visible *correction* rather than a quietly edited sentence.
11. **A command requirement could be declared, advertised and unreachable — and the gate written to catch
    that did not.** `editableTextFocus` and `selection` existed as `CommandRequirement` cases that no command
    used and no `CommandContext` could satisfy (`hasEditableTextFocus` and `hasSelection` were hardcoded
    `false`), so their "Needs a text field" / "Needs a selection" palette wording was unreachable. Found only
    by tightening `testEveryRequirementIsExercisedByTheCatalogue`, whose comment had promised this check all
    along while its code verified only that a *used* requirement was satisfiable — not that a *declared* one
    was used. Both are deleted; the gate now enforces both directions. A third dead field,
    `CommandContext.isIncognito`, is read by nothing and is **recorded here rather than removed**, because
    deleting it is a call about private windows, not a correctness fix (§7 records the decision).

---

## 6. The risks that will bite, and what they cost last time

Every one of these was measured the hard way. They are here so they are not re-learned.

- **A fixed CDP port is not safe, because IPv4 and IPv6 loopback are independently occupiable.** A real
  Chrome held `127.0.0.1:9222` while CEF bound `[::1]:9222`; every client pointed at `127.0.0.1:9222`
  would have driven **Chrome**, not us. Hence an ephemeral port plus CEF's own `DevToolsActivePort` file.
  **And the file had to be verified, not just the port** — an early build published an address family
  nothing was listening on, because the port had been checked and the file had not.
- **CDP is unauthenticated and unaudited.** An outside agent's session fell back to CDP because the
  authorized surface had nothing to *do* — which is the single strongest argument for finishing the agent
  read family. A page can reach a CDP port; keep it off by default and treat enabling it as a decision.
- **A synthesised click is not a click.** `System Events`' `click at` performs an *accessibility press*: it
  hit-tests and invokes, and no mouse event is generated — so a working `NSEvent` monitor looked broken.
  When the thing under test is an event handler, the harness must produce the event.
- **Closing a tab once destroyed the window.** `tab.close()` tore down the `NSWindow` CEF was hosting its
  view in. The fix detaches the view first. Symptom: ⌘W "closed the window".
- **⌃⌘F made the window unrecoverable, and macOS persisted it** — every later launch came up windowless.
  The window was made non-fullscreenable as a stopgap. It is implemented again (2026-10-28): the command
  targets the controller's `hostWindow` rather than `NSApp.keyWindow`, and `FullScreenSmoke` records the
  same window visible at `1/1/1` across the round trip.
- **Profile ids are re-minted every launch** while the workspace persists them, so from the second launch
  every persisted id named nothing and **every tab silently ran in the global context** — isolation not in
  force, nothing failing, nothing logging. Identity is re-pointed **by name** now, and the lesson is that a
  silent fallback is the worst kind.
- **A gate that fails for a reason other than the code teaches people to re-run it.** A flaky Unix-socket
  test was a **real race**: a stopped listener `unlink`ed a newer listener's path. Chase flake.
- **The menus were lying.** 37 of 68 commands were advertised and unbuilt, 26 of them drawn *enabled*.
  A menu that offers what it cannot do teaches the person to distrust every item in it. They are drawn
  disabled now, and the set is a ledger that should only shrink.
- **A dead menu item was load-bearing**: `cmd.closeWindow` held ⌘W purely so SwiftUI's own Close could not
  take it and strand an app with no New Window. Removing the exception required fixing ⌘W first.
- **The vendored CEF wrapper has a data race, and it is not ours to patch.** A live run logged
  `warning: data race detected: @MainActor function at CefKit/BrowserClient.swift:405 was not called on the
  main thread` — a CEF C callback reaching a `@MainActor` method, inside `.build/checkouts/CefSwift`. That it
  happened is measured; *what triggered it* (a navigation, a reload, something else) is **not**, and is not
  claimed here. It is upstream, a fix under `.build/checkouts` is re-resolved away, and a data race in the
  engine wrapper is exactly the kind of flakiness that would be blamed on this app. Watch it, and report it
  upstream rather than working around it.
- **`set frontmost` is not a guarantee, and a synthesised key goes wherever the frontmost window actually is.**
  AppleScript's `set frontmost of (first process whose unix id is …) to true` **races a person** and loses
  silently. One run typed ⌘1/⌘2/⌘3/⌘F into a different application altogether, and a region capture then
  photographed that application's window — `screencapture -R` takes a screen **region**, not a window, so it has
  no idea whose pixels it is copying — and a rectangle computed at launch frames the wrong thing if the window
  has moved since, so it is re-read immediately before the capture, for the same reason. The fix is to *prove*
  frontmost-ness rather than request it: read
  `unix id of first process whose frontmost is true` immediately before **every** key and **every** capture, and
  skip — loudly — when it is not ours. Compare the **unix id**, never the name: two CrabApp instances run side by
  side and the name cannot tell them apart.

---

## 7. Decisions: locked, and open

**Locked — do not re-litigate without recording why** (`AGENT-SURFACE.md` §Locked decisions, plus):

| # | Decision |
|---|---|
| 1 | **Local agents only**; a web page is never a principal. No WebMCP/`navigator.modelContext` tool is ever surfaced. |
| 2 | **Windowed rendering first**; off-screen stays a later optional swap — keep the render path swappable. |
| 3 | **Tier 3 (remote MCP) deferred indefinitely.** Tier 1 + tier 2 are v1. |
| 4 | **The agent gets a dedicated profile by default**; reaching the user's identity is an explicit escalation. |
| — | **CEF, quarantined behind the seam**; a script enforces it. |
| — | **D1** ephemeral CDP port read from CEF's own file. **D2** in-house deterministic L0 in Swift (no OPA/Cedar). **D3** provenance on every result. |
| — | **App Sandbox off**. Bundle id `com.chesterhillsolutions.crabscape`. |
| — | **No telemetry.** (Which is also why §5.4 — nothing is measured — is a problem to solve another way.) |
| — | **⌃⇥/⌃⇧⇥ and ⌘1…⌘9 both address the sidebar's unpinned tabs.** The unit of "tab" is therefore what a person can *see*, and the cost is stated: with a split open, ⌃⇥ switches the tab the active pane shows rather than moving focus between panes. Pane **focus** now has its own binding — **⌥⌘↑/↓** move the active pane in layout order and wrap (resolved in Wave 4's SP5; `CommandCatalog.cmd.nextPane` carries why the *vertical* siblings of the space switcher, rather than iTerm's ⌥⌘←/→, which this app spent on spaces). ⌃⇥ is unchanged. |
| — | **A browser chord that is also a text field's editing key defers to the field.** ⌘Z/⇧⌘Z carry the requirement `noEditableTextFocus`, which `BrowserController` now reports from the real first responder (an `NSTextView`, i.e. a focused field editor). It is a **requirement, not a branch inside the dispatcher**, because the dispatcher already declines an *unavailable* chord — "the command is unavailable" is its rule for letting a key through — so a special case would be a second place deciding what a key means. |
| — | **A command requirement that nothing can use is deleted, not exempted.** `editableTextFocus` and `selection` were declared requirements no command used and no `CommandContext` could satisfy (their backing fields were hardcoded `false`), so their palette wording was unreachable; both are gone and `testEveryRequirementIsExercisedByTheCatalogue` now asserts that *every declared* requirement is used **and** every used one is satisfiable. The third dead field, `CommandContext.isIncognito` (read by nothing), is a product call about private windows rather than a correctness fix, so it is recorded in §5, not deleted here. |

**Open — needs the maintainer, not more code:**

1. **History scoping — decided and shipped (SR-9).** Scoped by profile, with an incognito profile writing
   nothing. What is left open is narrower: is `read:sidebar` the right capability for history, or does the
   one piece of data that is not a property of any tab want a capability of its own?
2. **Is whole-window full screen stable on every target Mac?** The live smoke covers one machine and
   one display arrangement. Proper page fullscreen (**[kit]** `didChangeFullscreen`) is still a separate
   concern for video.
3. **Should extensions be promised?** The spike answered the *access* half: not through this kit or this CEF
   (§4.I). What is left is a product question with a cheap test — run `--load-extension` once and look. Until
   it runs, extensions stay unpromised.
4. **What is the "multi-party" shape?** N concurrent agents with identity and an activity feed, or one
   trusted agent at a time? The transport and the audit log both need to know.
5. **How do we learn about crashes** with no telemetry? Opt-in crash reports, a local log a person can
   attach, or nothing.
6. **What is the first-run experience?** Today: one blank tab and a menu of 25 disabled items.

---

## 8. Historical next-ten snapshot

Chosen so each one is small, verifiable, and either removes a lie or makes the product demonstrably better.
The current queue is in [`MASTER-PLAN.md`](MASTER-PLAN.md); the list below is historical.

**Status, mid-Wave-2:** items 3 and 4 below are rewritten because their predecessors landed (S13 and S14);
items 1 and 10 are the same thing seen twice — both need a window, which no agent can open. This list gets a
full pass at the wave's integration step rather than a half-pass now.

1. **Verify Wave 1 in a running window — two of its three automated checks are green, and it is now one
   command.** The old premise ("the one item no agent can do") was wrong: an agent *can* open a window, because
   a scratch instance made with `CRAB_SUPPORT_DIR` coexists with the person's (Chromium's lock is
   per-directory). It is now **`spike/tools/wave1-window.sh`**, self-contained — it serves its own fixture,
   carries the MCP probe, and builds the input helper to a *stable* path so macOS has to be asked for
   Accessibility once rather than every run. **Measured green:** `get_distilled_dom` returns real structure from
   a real page (title, `lang`, headings, links — no input, so nothing can skew it), and **⌘1, ⌘2 and ⌘3 each
   move the model's selected tab to the tab they name — 3 of 3** — confirmed through `get_active_context` rather
   than through pixels. **⌘F is still inconclusive, and the reason is written down instead of guessed:** the
   capture shows no find bar at top-trailing, and `cmd.find` requires only `.activeTab`
   (`CommandCatalog.swift:287-295`), so a focused omnibox does *not* excuse it — but a capture is a rectangle of
   the *screen*, and its pixels showed structure this session could not account for in a workspace with exactly
   one window, so the absence of a bar is not evidence of a defect. The tool now re-proves the rectangle at
   capture time and reports the window count. **The four remaining checks name their exact route** (`--owed`):
   none of them declares a shortcut, so each is a menu item — Mute Tab, Show/Hide Toolbar, Essential Keyboard
   Shortcuts, Show/Hide Sidebar — and none has an oracle an agent can read, which is why they are a person's
   job and not the tool's. **Two of this item's own instruments lied first**, which is worth more than the green
   checks: the tool "asked" the input helper whether it was trusted by calling a subcommand it never had, read
   the resulting *usage* error as "not trusted", and skipped both keyboard checks on a machine where they worked
   (trust is now discovered by trying, which is safe because the helper posts nothing and exits 3 when it is
   untrusted); and the chord check compared each chord against the *launch* selection, which hid ⌘3 behind a
   coincidental match — it now compares against the previous observation, which is what "a change, not a match"
   has to mean to be true.
2. **The L1/L2 injection-detection layer and its eval harness** (§12) — the safety work the acting surface
   makes urgent, because `click` and `type_text` are the first verbs whose *input* a page can influence. Every
   payload that works becomes a permanent test; that harness does not exist yet.
3. **`press_key` / `scroll` / `select_option`** — the rest of §4's Act list, each now a small verb on the
   seam `click` built (S13 and S14 landed in Wave 2, so this list's previous items 3 and 4 are done).
4. **A scripted acting harness** — a local page with a click handler and an `input` listener, driven over
   `spike/tools/cdp-drive.mjs`, proving a page sees `isTrusted === true` and observes the typed text. That is
   the *evidence* for Wave 2's central claim, and until it exists the claim is reasoning.
5. **The page context menu** — our own, instead of CEF's default.
6. **Permission prompts** — the trust surface camera, microphone and geolocation need, and a prerequisite
   for §E.
7. **A measurement harness** — cold start, idle memory, memory per tab. Three numbers before any performance
   claim, because §5.4 says nothing is measured today.
8. **The signing certificate** — the only item that unblocks a whole column (keychain, passwords,
   sandboxing, notarization, distribution).
9. **The chat surface** (planned as Wave 3) — the front door: a pane in which an installed CLI drives this
   browser through `crab-mcp`, so the authorized surface becomes the easy one. It also forces §7.4's
   multi-client question into the open.
10. **The `--load-extension` experiment** — the spike found CEF's extension API absent from the pinned
    distribution itself, so the only question left is whether the raw Chromium switch still works. One
    launch, and it decides whether extensions are ever promised.

---

## 9. Keeping it honest — the house rules

This project's quality is mostly in these, and they are cheap to keep and expensive to lose:

1. **Measure, then claim.** Every substantive statement names how it was checked, and things that were *not*
   checked say so. "Unverified" is a legitimate answer; a confident guess is not.
2. **Prefer deleting a lie to adding a feature.** A dead shortcut, an advertised-but-unbuilt command, a
   field nothing can populate — worse than a gap, because it teaches distrust.
3. **One registry, many surfaces.** A second path for an action drifts; and the drift is invisible.
4. **A gate must fail for the right reason.** A flaky gate is a bug. Fix it or delete it.
5. **Docs land in the same commit as the code.** Several defects here were found by *reading the docs
   against the code*.
6. **Record the reasoning, not just the result** — especially the wrong turns, because they are what stops
   the next person repeating them.
7. **Fail closed at the boundary, and say so.** Refusing with a typed error beats succeeding quietly.
8. **Delete the ledger row.** When work lands, the README's "not built yet", `CommandCatalog.unimplemented`,
   `AGENT-SURFACE.md` §10 and `PIPELINE.md` all shrink. A queue that never shrinks is a wish list.
