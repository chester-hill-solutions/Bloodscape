# crab-browser — architecture blueprint (derived from the Arc.app RE)

Source of the analysis: [`re/REPORT.md`](re/REPORT.md) and the raw Evidence in `re/raw/`.
This document converts what we learned about Arc into decisions for crab-browser.

> **Provenance / ethics.** Arc is proprietary software (© The Browser Company). Everything
> here is *architectural inspiration and public product behaviour* recovered from a
> legitimately installed copy. Do **not** copy Arc's assets, strings, icons, nibs or code.
> Reimplement the ideas. Note also that Arc ships no license for its design system.

---

## 1. The engine decision (make this first)

> **Decision: CEF (Chromium Embedded Framework).** Rationale: real Chromium means DevTools/CDP and
> web-compat parity; the native chrome stays ours in Swift/AppKit — the same shape as Arc, minus the
> maintenance of a fork. Accepted costs: ~150 MB framework, ObjC++/C++ glue at the boundary, and
> per-release binary + codesigning work.
>
> **Correction (2026-10-23, from the extension spike).** This read *"real Chromium means extension
> support, DevTools/CDP…"*, and the extension half is **not** something this engine choice delivers
> today. CEF's extension API is absent from the pinned distribution *itself* — `cef_extension.h` does not
> exist in it, `cef_request_context_capi.h` has no `load_extension`, and `ccef_symbols.h` resolves no
> extension symbol, so there is no Swift wrapper to add because there is no C API to wrap. The linked
> Chromium still ships `ExtensionService`, and the raw `--load-extension` switch is a lever — untested,
> and our tabs are Alloy-embedded, which CEF's own docs call extension-less. **The decision stands on the
> half that is real and shipping: CDP**, which `WKWebView` cannot provide at all. So this correction
> changes the *doc*, not the engine — and it is kept rather than quietly deleted, because "one of our two
> stated reasons was wrong" is worth a reader's attention.
>
> CEF also gives us **CDP** for free, which is the foundation of making the browser
> agent-drivable — see [`AGENT-SURFACE.md`](AGENT-SURFACE.md).

Arc's single biggest structural fact: **it is a native Swift app around a forked Chromium
(`ArcCore`, Chromium 150), not Electron.** That buys native AppKit/SwiftUI chrome (the
sidebar, spaces, easels) with a real Chromium renderer underneath. It also costs them an
enormous maintenance burden — they ship a 466 MB framework and track Chromium branch
`7871` by hand.

| Option | Chrome compat | Native feel | Cost | Verdict for crab-browser |
|---|---|---|---|---|
| **WKWebView** (Safari/WebKit) | Partial (no Chrome ext store, no CDP) | Best, zero engine work | Low | Best if you want a *Mac-native* browser and can live without Chrome extensions/DevTools parity |
| **CEF** (Chromium Embedded Framework) | High | Good (you own the chrome) | Medium — ~150 MB, C++ glue, per-release binary | **Recommended default**: real Chromium, manageable, no fork |
| **Forked Chromium** (what Arc does) | Total | Total control | Very high — build infra, security patches, 200 MB+ | Only if you must change engine internals |
| **Electron / Tauri** | High / OS webview | Weakest (a web page pretending to be an app) | Low | Fine for a utility browser, wrong for a "native-feeling" one |

### "From scratch" means three different things

Worth being precise, because the phrase usually conflates them:

1. **Write the web engine** (HTML parser, CSS layout, JS engine, compositor, networking, sandbox).
   This is the option people mean and the one that isn't viable. It's millions of lines and a
   permanent security liability. The only serious attempts are **Ladybird** (genuinely
   from-scratch: LibWeb + LibJS) and **Servo** (Rust engine). Both are impressive and neither
   is a daily-driver replacement, and neither has extension compatibility. Microsoft had a
   full engine team and abandoned EdgeHTML for Chromium.
2. **Own the whole browser by forking Chromium** — Arc's path. Viable for a funded team;
   466 MB of `ArcCore`, ongoing branch tracking, and you ship the security patches yourself.
3. **Build the browser *product* from scratch on top of a borrowed engine** — the spaces,
   sidebar, tab model, command bar, theming, agent surface. This is what Arc actually did
   (532 first-party source files, 48 feature bundles), and it is **the bulk of the work
   either way**.

So the real decision is not "CEF vs from scratch". It's **"which engine"** — because under
every realistic option, the product layer is written from scratch by us. CEF only decides who
maintains the ~1% of the code that renders the web.

### The cost nobody mentions: security patches

Choosing an embedded Chromium makes us **responsible for shipping engine updates**. Chromium
ships security fixes weekly; a browser that lags them is a liability, not a product. CEF
releases trail Chromium, so there is always a window where we are the bottleneck.

`WKWebView` inverts this completely: WebKit ships with the OS, Apple patches it, our bundle
grows by zero bytes, and there is no signing or helper-bundle work at all. If crab-browser
turns out not to need Chrome extensions or CDP, **WKWebView is the better engineering choice**,
and that's the one alternative genuinely worth revisiting.

What argues against it: no Chrome extension support, no CDP (so the agent surface in
[`AGENT-SURFACE.md`](AGENT-SURFACE.md) §1 loses its page-level half and Playwright/Puppeteer
compatibility), and much less control over the network stack and process model.

**Re-evaluate this decision if** CDP ever drops off the roadmap. Extensions can no longer be a reason
*for* the choice — they are not reachable through this kit and this CEF (see the correction above) — so if
extensions ever become a product requirement, *that* is the moment this decision reopens, and what decides
it is whether the `--load-extension` switch works. Both halves used to matter; only one of them is still a
capability we control.

Arc's `ADK` module (`ADKApplication`, `ADKClient`, `ADKBrowserDelegate`, `WebContent`,
`ADKFeatureFlagsBridge`) is exactly the **engine-abstraction boundary** you want: the app
layer never talks to Chromium directly. Build that seam regardless of engine — it is what
makes `Frameworks/ARC` (features) testable and engine-swappable.

```
crab/
├── EngineBridge/        # ADK equivalent: the ONLY place that touches CEF/WKWebView
│   ├── EngineApplication, EngineTab, EngineNavigation, EngineProfile
│   └── EngineDelegate protocol (didNavigate, didCreateTab, permissionRequest…)
├── Clients/             # effect layer (Arc: ARCClients, 124 files)
│   ├── HistoryClient, BookmarksClient, DownloadsClient, KeychainClient,
│   │   FavouritesClient, FaviconClient, FeatureFlags, Telemetry, MachineID
├── Foundation/          # shared models + utilities (Arc: ARCFoundation/BaseModels)
├── UI/                  # design system: colours, type scale, icons (Arc: ARCUI)
└── Features/            # one dir per feature (Arc: Frameworks/ARC/Sources)
    ├── AppShell/  Sidebar/  TabStrip/  CommandBar/  Spaces/  SplitView/
    ├── Library/   History/  Downloads/  Settings/  Profiles/  Extensions/
└── AgentSurface/        # MCP + CDP; see AGENT-SURFACE.md. Nothing depends on it.
```

### CEF mapping for `EngineBridge`

`EngineBridge` is the only module that links CEF. Everything above it sees Swift value types.

| crab concept | CEF surface |
|---|---|
| `EngineApplication` | `CefInitialize` / `CefRunMessageLoop` (CEF needs the main thread; on macOS this means driving it from the AppKit run loop via `CefDoMessageLoopWork` or a `CefRunMessageLoop` on a dedicated thread) |
| `EngineTab` (browser process side) | `CefBrowser` + `CefBrowserHost` |
| tab lifecycle / popups | `CefLifeSpanHandler` (`OnAfterCreated`, `OnBeforeClose`) |
| navigation + load state | `CefLoadHandler` (`OnLoadingStateChange`, `OnLoadError`) |
| URL/scheme policy, navigation filtering | `CefRequestHandler` (`OnBeforeBrowse` only — `OnBeforeResourceLoad` is **not** wired; see "As built (M3 remainder)" below) |
| favicon / title / SSL state | `CefDisplayHandler` |
| permissions (camera/mic/geo) | `CefPermissionHandler` |
| context menus | `CefContextMenuHandler` |
| downloads | `CefDownloadHandler` |
| renderer-side work (Boost injection, JS) | `CefRenderProcessHandler` + `CefV8Handler`, and `ExecuteJavaScript` from the browser side |
| `EngineProfile` | `CefRequestContext` (one per profile → isolates cookies/cache/storage) |
| embedded DevTools | `CefBrowserHost::ShowDevTools` |

Two things to decide early because they're hard to retrofit:
1. **Windowed vs off-screen rendering.** Windowed (`CefWindowInfo` → NSView) gives native
   input/IME/fullscreen for free. Off-screen (`CefRenderHandler`) gives total control over
   compositing (needed for Arc-style split views, rounded corners, custom tab animations) at
   the cost of implementing input, IME, and accessibility yourself. Arc effectively does the
   latter. **Decided: windowed first** — off-screen stays a later, optional swap behind the
   same seam (locked decision 2, [`AGENT-SURFACE.md`](AGENT-SURFACE.md)).
2. **Helper process bundle layout.** CEF requires the `Chromium Helper` variants (GPU,
   Renderer, Alerts) inside `Contents/Frameworks`, signed with the same team ID and with the
   right `LSMinimumSystemVersion` — mirror the layout observed in `ArcCore.framework` (§2).

### Known integration issues

**Per-profile storage is not in force — and it is a *security* claim, not a storage detail.**
`AGENT-SURFACE.md` §6 (locked decision 4) says an agent "gets a dedicated profile by default ... so it
never touches the user's logged-in identity unless they deliberately escalate". That is not what happens
today. Measured four ways before it was believed:

- CEF logs `ERROR:…chrome_browser_context.cc:116] Cannot create profile at path
  …/crab-browser/Profiles/<name>` on **every** launch — on a clean install, and for every name tried
  (including one prefixed away from Chromium's own `Default`).
- The profile **does** resolve when a tab is created — instrumented: `makeTab profile=… known=true`, with
  the same id the workspace holds — so the context is attached and handed to
  `cef_browser_host_create_browser_sync` (`CefBrowser.swift:320`). The plumbing is not the fault.
- A page's `localStorage` marker **does not survive a relaunch**, and the profile's own directory stays
  empty while Chromium writes instead under the global user-data directory (`…/crab-browser/Default/`).
  So the *persistent* profile is not what the page ends up using.
- An **in-memory** context (`CefProfile.incognito()`, i.e. an empty `cache_path`, which skips Chromium's
  profile machinery) creates cleanly: **zero** error lines. That is the one lever that behaves.

One wrong turn is recorded because it was convincing: renaming the profile away from `Default` *looked*
like it fixed the error line, and did not — the count was read *before* any page had loaded, so nothing
had tried to create the context yet. The error names the renamed path too. (The rename survived as a
guard against a collision that would bite if creation worked; it is not a fix.)

**Both halves are now resolved, one by fixing and one by choosing.** The profile boundary is *real*: the
app creates an **Agent** profile and space, the agent's tabs live there, a tab's browser is created from
its space's profile, and isolation was verified the only way it can be — the same origin in both
profiles, with neither page able to read the other's `localStorage` and the agent's storage leaving
nothing on disk. The user's tabs keep the global context deliberately, so their cookies and sessions
persist exactly as before.

And per-profile **persistence** is not broken any more, it is *absent by choice*: `CefProfile.default`
for the user (the global context, which is what their tabs always used) and `CefProfile.incognito()` for
the agent. The impossible middle — a persistent per-profile context — is no longer attempted, which also
removes the error line this section was originally about.

One gap remains and is the honest one to name: **the tools are not scoped to the agent's profile.**
`list_tabs`, `get_page_text`, `navigate` and the rest address a tab by id and do not check which profile
owns it, so §6's "an agent is bound to one profile" holds for where its tabs live and not yet for what it
may address. That is a slice of its own — the check is the same lookup this pass added — and until it
lands the profile boundary protects the agent's tabs' isolation rather than the user's.

**Custom-scheme handlers do not reach our tabs, so CefSwift's JS bridge is unusable for page reads.**
CEF registers a custom scheme's handler factory per **request context**, and CefSwift's bridge uses the
*global* function (`cef_register_scheme_handler_factory`, `CefRuntime.swift:222`) — which does not apply
to the per-profile `cef_request_context_t` our tabs are created with (`CefProfile.swift:128`). Measured
both ways in one run: the same `fetch('cefswift://bridge/<name>', …)` returns **200** from a page created
in the global context and **`TypeError: Failed to fetch`** from a tab of ours. The consequence is worth
generalising beyond this one bridge: **any future feature that relies on a custom scheme must be tested
from a profile-scoped tab, not from `about:blank` opened over CDP**, or it will look like it works. Page
reads therefore travel over the page's console (`didReceiveConsoleMessage`), which every context has; see
`AGENT-SURFACE.md` §7 and `CefPageTextRelay`.

**CefSwift calls `@MainActor` code off the main thread.** Running the app produces a continuous
stream of:

```
warning: data race detected: @MainActor function at CefKit/BrowserClient.swift:405
         was not called on the main thread
```

Those lines are in `BrowserClient.makeExtendedHandlers()` — the CEF client callbacks
(`get_permission_handler`, `get_request_handler`, …) are invoked on a CEF thread and jump into
main-actor state without hopping. It is an upstream bug in the dependency, not in our code, but
it is a genuine hazard: Swift 6 only *warns* today, and the same access is undefined behaviour
that a future runtime could trap. Worth reporting upstream, and worth remembering if we ever see
a crash inside a CEF callback.

**CEF also logs frame-info timeouts** (`Timeout of new browser info response for frame …`) during
navigation. Benign so far — navigation completes — but noted because it appears in the same log
stream as real errors.

### Spike results (verified on this machine)

A throwaway spike lives in [`spike/`](spike/). It proved the following, so these are
*measured* rather than assumed:

| Question | Result |
|---|---|
| Does CEF boot in a SwiftUI app on macOS arm64? | **Yes** — via `CefSwiftApp` (installs a `CEFApplication` `NSApplication` subclass before anything touches `NSApp`, then initialises the runtime) |
| Does the helper-bundle layout work without hand-rolling it? | **Yes** — `CefSwift`'s SwiftPM plugin downloads CEF, assembles and signs the app. Five helpers: `Helper`, `Helper (GPU)`, `Helper (Renderer)`, `Helper (Alerts)`, `Helper (Plugin)` |
| Windowed embed into `NSView`? | **Yes** — `CefWebView` is an `NSViewRepresentable` wrapping a child `NSView` (Alloy runtime) |
| **Two browsers side by side in one window?** | **Yes** — confirmed visually and by process count: each web view gets its own renderer process. The split-view case does **not** require off-screen rendering |
| Is CDP reachable, i.e. is the agent surface foundation real? | **Yes** — `/json` returned both page targets with correct titles |
| Cost | CEF `148.0.10+chromium-148.0.7778.218`, `macosarm64/minimal` → **311 MB** `.app` |

Two findings that will bite later, both worth designing around now:

1. **CEF's remote-debugging listener binds *a* loopback address — but which one is not fixed.**
   The spike saw `[::1]:9222`, *not* `127.0.0.1:9222`, and it was tempting to read that as "IPv6
   only". It is not: a later run of the same build listened on `127.0.0.1` instead, so the address
   family is a variable, not a fact about CEF. That matters because a hard-coded address is still a
   guess, and a discovery file does not help if it names the wrong family — it just moves the guess
   one field to the right. Two consequences: clients must **discover** the address rather than
   assume one (see "As built (M4, read-only)" below), and **9222 is a contended port** — a Chrome on
   `127.0.0.1:9222` and crab on `[::1]:9222` both bind successfully and neither listener can see
   the other, so a client pointed at the wrong family silently attaches to **Chrome, not
   crab-browser**.
2. **Ad-hoc signing** is what the spike produced (no codesigning identity present). Fine for
   development; a real Team ID is required before the sandbox works, before keychain grants
   persist across rebuilds, and before distribution.

Reproduce:

```sh
cd spike
swift build
swift package --allow-writing-to-package-directory --allow-network-connections all \
      cef bundle --product CrabSpike
open dist/CrabSpike.app
```

### M0 built: the seam is real, and it holds

The spike has been replaced by the actual repository structure, with the dependency rule
enforced by the build graph **and** by `scripts/check-engine-seam.sh` (which fails if any target
outside `CefEngine/` and `CrabApp/` imports CEF).

```
Sources/
├── EngineBridge/   protocols + value types only — no CEF, no product logic
├── BaseKit/        (M1 stub)
├── UI/             EngineWebView — hosts a tab, lazily, on viewDidMoveToWindow
├── Features/       BrowserModel + BrowserRootView — two panes, no CEF anywhere
├── AgentSurface/   (M4/M5 stub; nothing depends on it)
├── CefEngine/      the ONLY module that imports CefKit/CefSwiftUI
└── CrabApp/        composition root — the ONLY place that picks a backend
```

M0's exit criteria are met: two panes render side by side built entirely through the seam, and
the same dependency-free CDP driver from the spike still drives the new build — with the pane
title updating in the UI from `EngineTabDelegate` callbacks, proving the seam works in **both**
directions.

Two findings from getting it running, both worth designing around:

1. **An ad-hoc-signed *release* build blocks launch on a modal keychain prompt.** `cef bundle`
   builds in release, and CEF's `safeStorage = .automatic` resolves to the **real keychain** for
   release builds — so the *"wants to use your confidential information stored in 'Chromium Safe
   Storage'"* dialog appears and, being drawn by `securityd`, **blocks startup**: no window, no
   renderers, no CDP. This is not merely "grants won't persist" — it stops the app. Development
   therefore sets `credentialStorage: .ephemeral` (CEF's `--use-mock-keychain`); production,
   once there is a real signing identity, uses the keychain Chrome-style. **This makes the
   `SIGNING.md` blocker more urgent than first documented.**
2. **Killing the app without answering that prompt leaves a zombie dialog.** The prompt is owned
   by `securityd`/`SecurityAgent`, not by the app, so it survives the process. This cost real
   debugging time — it looks exactly like a live bug, and only killing the app and observing
   that the dialog *remains* proves otherwise. It also cannot be dismissed programmatically
   without assistive access.

Also confirmed: CEF applies the mock-keychain policy through
`onBeforeCommandLineProcessing`, so the switch does **not** appear in `ps` output. Absence from
the process command line is not evidence that the policy was not applied.

### As built (M3 remainder)

The last M3 row — settings, context menus and ad/tracker blocking — landed after the core slice,
and three decisions are worth recording because they constrain what comes next.

**Blocking is a navigation filter, not a subresource filter, and the seam says so.** A new
`EngineNavigationDecision` value type (`Sources/EngineBridge/EngineNavigationDecision.swift`) is
the seam's request half, shaped like `EngineDownload`: the engine proposes, the product decides.
`EngineTabDelegate` gained `engineTab(_:decideNavigation:)` with a default of **`.allow`** — the
opposite of `decideDownload`'s default, deliberately, because a forgotten download policy produces
no file while a forgotten navigation policy that *denied* would produce a browser that loads
nothing. `CefEngineTab` translates it from CEF's `decidePolicyForNavigation`. CEF raises that
callback for **top-level and sub-frame** navigations, so the filter cancels an ad iframe and a
tracker redirect as well as a whole-page hop. It is **not** raised for a subresource inside an
already-loaded document: an inline `<img>` or `<script>` served from a blocked host still loads,
because that needs `get_resource_request_handler`, which `CefSwift` deliberately leaves unset (see
the comment at `CefKit/BrowserClient.swift:740-742` in the vendored package). We did **not** patch
the vendored dependency: `.build/checkouts` is re-resolved away, so an edit there is a change that
silently disappears. The handler-mapping table above is corrected to match — `OnBeforeBrowse` is the
hook; `OnBeforeResourceLoad` is not wired.

**Settings are an in-window overlay, not a SwiftUI `Settings` scene.** `BrowserSettings` is a value
type and `SettingsStore` follows the `HistoryStore`/`DownloadStore` snapshot pattern (`settings.json`
in Application Support, with a `load` that is total over a missing or corrupt file). It is reached
through the existing `cmd.preferences` (⌘,) and an `isSettingsPresented` flag rather than a native
`Settings` scene, because a scene auto-adds its own "Settings…" menu item — and this project already
shipped that exact duplicate-menu-item bug with Undo/Redo. The overlay keeps the command registry
the single source of truth. Every field is wired, not merely stored: the search template is passed
to `Omnibox.url(for:searchTemplate:)`, a new tab with no address lands on the new-tab URL, the
homepage is applied to a *fresh* workspace's blank startup tab only, and `restoreSessionOnLaunch ==
false` starts from `Workspace.bootstrap` instead of loading the saved workspace.

**`perform(_:target:)` makes a context menu honest.** The original `perform(_:)` acts on the active
pane. A context menu must act on the row that was right-clicked instead, so `BrowserController`
gained `perform(_:target:)`, and the old `perform(_:)` is now a thin forwarder passing the active
item — which is why every existing call site is unchanged. `ItemContextMenu` never talks to the
controller; the sidebar passes the right-clicked `item.id` through the closure, so a menu opened on
a background tab moves *that* tab rather than whichever pane happens to be active.

**Addressing by item, and creating a browser for a tab nothing is displaying.** The agent surface
needs *drive tab X* to work for a tab that is not the active pane and whose window is not even open,
so `BrowserController` named the item instead of the active pane: `navigate(itemID:to:)`,
`reload(itemID:ignoringCache:)`, `stopLoading(itemID:)` and `tab(for:)`, with `navigateActive(to:)`
now a one-line forwarder. The omnibox is rewritten only when the target *is* the active pane, so
driving a background tab cannot edit the address bar out from under whoever is reading it. This is
where the earlier `perform(_:target:)` overload pays off: `cmd.reload`, `cmd.forceReload`,
`cmd.stopLoading`, `cmd.back` and `cmd.forward` are target-aware now, and the no-argument overload
still defaults to the active item, so the menu bar and ⌘K behave exactly as before.

**Windowed CEF couples browser *creation* to a window, not lifetime — so that is the only thing to
break.** Windowed CEF (the render path chosen above) will only create a browser in a parent view
that is *already in a window*, and `EngineTabHostView` creates its browser from
`viewDidMoveToWindow`. Before this change a browser therefore existed only for a tab that was
currently in a pane. `ensureTab(for:)` hosts the browser in an offscreen `NSWindow` the app owns,
which is created once, lazily, and never ordered front or made key: it is `alphaValue = 0`,
`ignoresMouseEvents`, `hasShadow = false`, `isExcludedFromWindowsMenu`, and `collectionBehavior =
[.auxiliary, .ignoresCycle]`. CEF needs a parent view that is in *a* window, not a *visible* one, and
each of those traits is what stops the host from flashing on screen or taking focus from the person.
Lifetime was never coupled to the window — browsers survive the user's window disappearing (CDP
still lists and drives them) — so only creation needed a home, which is why the fix is small.
`makeTab(for:in:bounds:)` then applies the **retire-on-display** rule: if a tab that got a background
browser later gains a pane, `makeTab` closes the background browser and the pane creates its own,
rather than moving a windowed CEF browser's view between `NSWindow`s — which the kit does not
support. A tab therefore never has two browsers at once, and the address survives because it lives
in the model, not in the browser.

### As built (M4, read-only)

The tier-1 agent surface — stdio MCP with nine read-only, browser-model tools — landed on top of
the M3 addressing substrate. Four implementation facts are worth recording, because each one is a
decision that would look arbitrary without its reason, and one of them is a bug that was fixed
rather than a decision that was made.

**CDP is ephemeral *when asked for*, and off by default; the port is read from the file CEF
writes.** `EngineConfiguration` gained a `RemoteDebugging` enum (`disabled | ephemeral | fixed`)
plus a **fail-closed resolver**, `RemoteDebugging.optedIn(environment:settingsEnabled:variable:)`,
whose default is `.disabled`: `CRAB_CDP` (or the persisted `BrowserSettings.remoteDebuggingEnabled`)
selects `.ephemeral`, a value in 1024–65535 selects `.fixed(port)`, and anything unrecognised
leaves it off — a typo must not be the thing that exposes a machine. The environment variable
overrides the setting in **both** directions, so it can stop CDP as well as start it, and
`EngineConfiguration.development` takes `remoteDebugging:` as a parameter **with no default**, so
the decision cannot drift back on by accident. This is not a preference: with CDP on and the port
published, a field session reached this machine from an uninvited local process that read a
logged-in Google session and wrote to a live document, with no grant and no profile escalation
([`FIELD-NOTES.md`](FIELD-NOTES.md) §3). In-process CDP has no profile scope — the port is
process-wide and DevTools targets span every request context — so *whether it is switched on* is
the only boundary it has. The persisted opt-in is off by default and carries its own toggle in the
settings overlay's new **Advanced** section, whose caption states the cost plainly (a relaunch; the
port is unauthenticated; every signed-in page is readable as the user; it can be neither
password-protected nor profile-scoped). Two details make the ephemeral path work. First, ephemeral
is reached through the command-line **switch**, not
the settings field: `CefEngineApplication.makeCefConfiguration` leaves `cef.remoteDebuggingPort`
unset and sets `extraCommandLineSwitches["remote-debugging-port"] = "0"`. CEF's own header
(`cef_types.h`, the `remote_debugging_port` field) is explicit that the field takes **1024–65535**
to enable a fixed port, while `0` *via the switch* selects an ephemeral one and publishes the
chosen port — so setting the field to `0` would mean "disabled", not "ephemeral", and the field
stays unset while the switch does the work. Second, the chosen port is read from
`<cache-dir>/DevToolsActivePort`, which CEF writes itself (first line the port, second the
browser's WebSocket path); we invent no format and there is no probe-to-bind race.
`AgentSurfaceDiscovery.waitForDevToolsActivePort` polls that file from the app's launch path,
because CEF writes it *after* the runtime is up and a single read at launch can legitimately find
nothing. Verified live: the file held a five-digit port and `/json/version` answered on it with a
User-Agent containing `crab-browser/0.1`. (The hazard that motivated the change — a real Chrome
owning `127.0.0.1:9222` while crab bound `[::1]:9222` — was observed earlier on this machine; it
was not the state during this verification.)

**The published address is measured, not assumed — and this was a bug before it was a design.**
CEF chooses the loopback family for its DevTools listener and does not report which one it chose;
the same build answered on `127.0.0.1` in one run and `[::1]` in another. `LoopbackProbe`
(`Sources/AgentSurface/LoopbackProbe.swift`) therefore connects to whichever family actually
answers before the discovery file is written. Three details are load-bearing and easy to get
wrong. First, `LoopbackAddress` carries **two spellings** on purpose: `rawValue` is the URL form
(`[::1]`, brackets included) and `connectHost` is the bracket-free form (`::1`). They are not
interchangeable — `getaddrinfo` cannot resolve `[::1]`, so passing the URL form to it makes every
IPv6 probe report "unreachable" and the file then publishes the wrong address anyway, i.e. the probe
would reintroduce the exact bug it exists to prevent. Second, `canConnect` is a single
non-blocking connect with a 250 ms deadline, and it checks `SO_ERROR` **after** `poll` reports the
socket writable: writable is not connected, because the pending connect may have failed, and
without that check a closed port reads as reachable — the wrong answer to publish. Third, when CEF
publishes a port but nothing answers on either family, the host records `cdpPort: 0` ("not
available") instead of naming a port nothing is listening on. Publishing nothing is more honest
than publishing a lie.

The bug this replaces is worth recording precisely, because of how it survived an earlier check.
The first version hard-coded `cdpAddress: "[::1]"`, while the listener was on IPv4 — so a client
that followed the file, which is the whole instruction and the entire point of publishing one,
connected to nothing. It looked correct, which is the worst kind of failure for a discovery file.
It got through because the **port** was verified (`curl` against `127.0.0.1` explicitly, which
answers) rather than the **file** (whose address no one exercised). The reusable lesson, and the
reason `LoopbackProbeTests` drives the real path: **verifying a published port is not the same as
verifying the published file.** The fix is in and tested (9 tests, including one against a real
IPv4 loopback listener whose kernel-assigned port is read back, and one asserting a bound-then-
closed port reports unreachable); the file now names an address that answers, not one that is
merely plausible.

**The tier-1 channel is a Unix-domain socket the connection keeps alive itself.** The app hosts
the MCP server on an `AF_UNIX` socket (`0600`) under Application Support, and `crab-mcp` is a thin
stdio↔socket proxy — see `AGENT-SURFACE.md` §7 for why loopback TCP would have inverted the build
order and made tier 1 depend on tier 2. The subtle part is lifetime. `MCPServer.attach` captures
the channel **weakly** (a server and its channel reference each other by nature), and
`UnixSocketChannel` therefore keeps **itself** alive from its own dispatch read source, whose event
handler captures `self` strongly. A connection is not destroyed because whoever accepted it did
not keep a reference; if it were, the failure would be invisible — the socket stays open, the peer
waits forever, and nothing is delivered or reported. `close()` is the only way a connection ends,
and it cancels the source (which releases the handler, and so the channel). The descriptor is
captured by value for the cancel handler rather than routed through a `closed` flag, because the
first version closed the flag *before* cancelling and so leaked every connection. The proxy reads
the socket path from `agent-surface.json` and checks the recorded pid first, so a stale file
reports "not running" rather than "crashed". The record also carries **both endpoints** — the CDP
address/port and the socket path — plus `startedAt`, which makes it the one file a client should
read: the ephemeral CDP port re-mints every launch, so a client keys reconnection on the recorded
`pid`, not on the port (`AGENT-SURFACE.md` §7, "What a CDP client should read").

**Module layout: one library, two executables.** `AgentSurface` holds the whole surface —
`MCPProtocol` (JSON-RPC framing, the MCP subset), `MCPServer` (transport-agnostic dispatch over an
`MCPChannel`), `ToolCatalog` (the nine descriptors, their JSON schemas and typed argument
validation), `BrowserSnapshot` (the pure model→payload projection), `UnixSocketChannel`
(`MCPChannel` over an `AF_UNIX` socket, plus the listener and `connect`), `LoopbackProbe`
(measuring which loopback family answers), `AgentSurfaceDiscovery`
(the discovery record) and `AgentSurfaceHost` (the in-app listener, tool dispatch, and the bridge
from the socket queue to the main-actor model). `MCPServer` imports only `Foundation` and knows
nothing about windows, tabs or CEF; `BrowserSnapshot` is pure and takes no controller, engine or
I/O. The `crab-mcp` executable (`CrabMCP`) owns no state and no protocol — it reads the discovery
file, connects, and copies lines both ways — so the MCP implementation exists exactly once.
`Package.swift` gained three things: the `AgentSurface` target (depending on `EngineBridge` and
`BaseKit`, and depended on by nothing — the leaf rule, `AGENT-SURFACE.md` §9), the `crab-mcp`
executable product and `CrabMCP` target, and a separate `AgentSurfaceTests` target so the surface
is testable without the app, the controller or CEF. `CrabApp/CrabMain.swift` is the composition root that instantiates
`AgentSurfaceHost` with a state provider and starts it one main-queue turn later — not inline,
because the socket accepts immediately and a tool call reads main-actor state with a `sync` hop,
so accepting before the run loop drains could block a fast client on a main thread still inside
`init`.

## 2. State model

Arc uses **swift-composable-architecture (TCA) + swift-dependencies** (confirmed via
`Stage/SourcePackages/checkouts/`). Its shape is worth copying even without TCA:

- One `AppState` (global) and one `WindowState` per window, each split into
  `+Concern` extensions: `AppState+Sync`, `+Windows`, `+Preferences`; `WindowState+Boosts`,
  `+Capture`, `+Library`, `+Undo`, `+WindowLayout`, `+SplitView`…
- Every mutation is an **action** through a reducer; effects are dependency-injected
  clients, never direct I/O.
- `WindowData` / `AppData` are derived views over state that the feature layer reads.

**Recommendation:** adopt the *structure* (single source of truth, action → reducer →
effect, one `+Concern` file per feature) even if you use plain `@Observable` + Swift
Concurrency instead of pulling in TCA. The extension-per-concern convention is what keeps
a 500-file app navigable.

## 3. Domain model (the genuinely hard part)

Arc's model, recovered from `BaseModels`, `StorableSidebar`, `WindowData+*` and `Arc.sdef`:

```
Application
└── Window (normal | incognito | little)      WindowState
    ├── Space[]            (profile-scoped, themed, ordered)   WindowData+Spaces
    │   ├── pinned items   (topApp | pinned)                   WindowData+TopApps
    │   ├── unpinned items (unpinned)  ← "tidy"/"clear" acts here
    │   └── folders / tab groups (nested, listLevel depth)
    ├── SplitView[]        (panes of window contents)          WindowData+SplitViewHelpers
    └── active tab / active space
```

Key facts to design around up front:
- **Three sidebar tiers**: `topApp` (favourite, always visible), `pinned`, `unpinned`.
  The AppleScript `location` enum proves this is the canonical taxonomy.
- **Items are not tabs.** A sidebar item is a union: `TabCellState`, `EaselCellState`,
  `ArcDocumentCellState`, `SharedObjectCellState` — i.e. a tab, a canvas, a note/document,
  or a shared object. Model `SidebarItem` as an enum from day one, or you will rewrite the
  sidebar later.
- **Spaces are per-window and per-profile**, with themes (`SpaceStyleEditor`,
  `WindowThemeUI`) and a colour scheme.
- **Everything is reorderable across containers** — Arc's `+Dragging`, `+MoveItems`,
  `+MoveTabToWindow`, `+ContentReparenting` files show dragging between spaces, windows and
  split panes is a first-class concern, not an afterthought.
- **Undo is a core subsystem** (`ArcUndoManager`, `WindowReducer+Undo`), not a per-view hack.

### As built (M1)

`Sources/BaseKit/` now holds the model its shape was argued for above:

| Decision | Why |
|---|---|
| `SidebarItemContent` is an **enum** (`tab` / `easel` / `document` / `sharedObject`) carrying per-kind payloads | every `switch` becomes exhaustive, so adding a kind is a *compile error* at each site that must handle it — not a silent gap |
| `SidebarItem` has **no `tier` property** | an item's tier is *which list it lives in*. Storing it in both places is the classic two-sources-of-truth bug: after a partial update the item and its container silently disagree |
| `Space` holds three **ordered lists** — `topApps`, `pinned`, `unpinned` | order *is* the model; position is the index, so there is exactly one source of truth. Matches `Arc.sdef`'s `location` enum |
| `SidebarItemID` is separate from `EngineTabID` | an item can outlive its browser (restored-but-unloaded tabs), which is what makes "close ≠ quit" expressible |
| `Profile.isAgentProfile` is a **model property** | locked decision 4 becomes inspectable and testable, so the agent surface can refuse by checking state rather than trusting a caller |
| `EngineBridge` has **no** `EngineWindowID` | the engine has no concept of a window. Windows are a product concept; the ID belongs here, not behind the seam |
| `Space` holds its **panes**, not `Window` (schema v3) | a space is a browsing context: its items and the panes showing them are one thing, so switching a space has to swap both. With the panes on `Window`, a space was a *filter* over one shared content area — switching changed the sidebar and left the pages showing the previous space's tabs. **This deviates from Arc's recovered model**, which puts `SplitView[]` on the window: their space selects *which single tab is visible*, so the window is the natural owner there. Ours shows *n* panes at once, and they are panes of a space's tabs, so the space is. Worth re-checking if a feature ever wants one split spanning two spaces |
| A pane carries its own `widthMode` | *how wide* a page is rendered is placement, not content — the same split that keeps the item owning the address. Per pane, so a fixed-viewport pane can sit beside a contained one |
| The space owns a nested `paneLayout` referencing its pane records (schema v6) | Each split owns a direction and fraction, allowing independently stacked and side-by-side groups. Pane IDs, item IDs and engine identities survive movement. `content` stays in spatial order; the renderer positions one flat set of stable browser hosts from `PaneLayoutGeometry`. Moves, rotations and completed resizes use `PaneLayoutEdit`, so each gesture is one undo step. Legacy `arrangement` describes the root and `share` retains old flat weights; old documents project into a tree without changing their pane records. `widthMode` remains the separate page-viewport choice |
| Focus is transient presentation over the configured pane tree | `BrowserController` scopes focus to the current space and follows its active pane. The same flat hosts stay mounted; hidden native pages/chrome cannot take person input. Restore reveals the exact configured tree, and focus never enters workspace persistence. The read-only `expanded_pane_id` distinguishes focused presentation from configured `pane_layout`. Equalization is a separate named `PaneLayoutEdit` that preserves topology and balances fractions by descendant pane count |

Edits are objects, not closures: `MoveSidebarItemEdit` records *where an item came from* when it
is applied, because a move changes two things (tier **and** index) and a naive undo that only
restores the tier leaves the item in the wrong position. `UndoStack` refuses to record a failed
edit, so it can never claim to undo something that never happened — and this is the same stack
the agent surface will route its mutations through (`AGENT-SURFACE.md` §8).

**Schema v3 moved the panes onto the space.** `content` and `activePaneID` now live on `Space`, and
`Window.panes` / `Window.activePane` are *derived* from the active space — so "which panes are showing"
cannot drift from "which space is active", because there is only one place that decides. A v2 file is
migrated by `WorkspaceMigration.migrateV2`, which puts the window's panes on the space that **was
active**: that is the space the person was looking at, and the only answer that keeps what was on screen
on screen. Every other space starts empty, which is now a legitimate state the UI renders (the
empty-space view) rather than a hole. This is the change that makes a space an instance rather than a
filter; the measurement that forced it and the live verification are in `ROADMAP.md` (M3).

## 4. Storage & sync

- Sidebar/window state serialised via a `Storable*` layer (`StorableSidebar`,
  `StorableWindows`, `StorableArchive`) — keep a versioned, migratable on-disk schema
  (`AppState+Sync`, `SiteSearchMigrations`, `WindowsData+Migration` show Arc migrating
  repeatedly; design for it).
- Per-profile Chromium data (cookies/history/cache) stays in the engine's own store.
- Arc syncs the sidebar through **both** Firebase/Firestore *and* CloudKit
  (`FirebaseSidebarSyncClient` + `CloudKitContainerClient`), with client-side encryption
  (`EncryptionClient`, `FirebaseSyncRemoteEncryptionClient`, recovery-phrase export).
  **For crab-browser: pick one** (iCloud/CloudKit on macOS is the low-effort, low-trust-cost
  choice) and encrypt before upload.
- Secrets in Keychain (`KeychainClient`), with a dedicated WebAuthn group for passkeys.

## 5. Command registry

Arc has **210 commands** (see `re/raw/arc-menu-commands.txt`), each defined once with
title + selector + SF Symbol + search keywords, and reused by the menu bar, keyboard
shortcuts, context menus and the command bar. Copy this:

```swift
struct Command { let id: CommandID; let title: String; let symbol: String
                 let keywords: [String]; let shortcut: KeyEquivalent? }
```

Register once → menu bar, ⌘K/⌘T command bar, context menus and the shortcut editor all read
from it. This is the cheapest large win and Arc's `WindowData+CommandBarHelpers` +
`CommandBar` module show the pattern.

## 6. Feature roadmap (phased, from Arc's 48 bundles)

Arc's own bundling tells you the build order.

**P0 — a browser that works**
`TabStrip`, `Sidebar` (pinned/unpinned), `URLInputter` (omnibox), `ContentPanel` (web view +
toolbar), `ContextMenus`, `Favicons`, `Downloads`, `History`, `Settings/Preferences`,
`Profiles` (basic), `Archive` (close ≠ quit), `RestoreData` (session restore), `AdBlocking`.

**P1 — the Arc differentiators**
`Spaces` + `SpaceCreation` + `SpaceStyleEditor` + `WindowThemeUI` (theming),
`SplitView` (split view + separate pane), `LittleBrowser` (Little Arc quick-peek window),
`Library` (Easels/Notes/Documents), `ImportFeature` (from other browsers),
`CommandBar` (ranked suggestions, incl. per-host de-dup — Arc's
`command_bar_behavior.json` lists figma/notion/google-maps/zoom as de-dup hosts),
`KeyboardShortcutsEducationFeature`.

**P2 — power features**
`Boosts` (per-site CSS/JS injection — note Arc ships both a modern `BoostsEditor` and a
"Legacy Boost (Advanced)" path; scope carefully), `Capture` (screenshot / full page /
portrait), `PictureInPicture` + `MediaControlsFeature`, `Translation`, `WebSearch`,
`ProfilesUI`, `Extension` management, `AutoArchive`/`SadTab` crash page, `Toasts`.

**P3 — monetisation / growth (Arc's business layer — optional, and mostly skip)**
`MembershipCard`, `ReferralCodeFeature`, `AuthFeature`, `DeleteAccountFeature`,
`SidebarBanner`, `GlowProgressLoadingIndicator`, `WelcomeToArcFeature`.

**Deliberately leave out** (Arc-specific or heavy): the full telemetry stack
(Datadog + Sentry + Segment + OpenTelemetry — pick at most one), LaunchDarkly (start with a
local flag file), Firebase/Firestore, the AI stack (`AskArc`/`AskInPage`/`LLM`/`WebSearch`),
`TypeTravel` (Arc's cross-app "type to travel" to other apps), `Cast`, `peekEmail`,
`joinLiveMeeting`, `sendCurrentTabToDia`, `MembershipCard`.

## 7. Design system

Arc's visual layer is asset-catalog driven (2,074 records, 963 renditions). Token names
recovered (`re/raw/assets-rendition.txt`) show a conventional semantic palette — mirror the
*naming*, define your own values:

`BackgroundColor`, `ForegroundColor`, `SecondaryColor`, `SecondarySurfaceColor`,
`ComponentBackgroundColor`, `ComponentBorderColor`, `SidebarBorderColor`,
`PageBackgroundColor`, `TextColor`, `TextColorForSelectedCells`, `AccentColor`/`Accent`,
`DarkAccentColor`, `ErrorMessageForegroundColor`, `CommandBarTextPrimaryColor` /
`…SecondaryColor` / `…RowHoverBackgroundColor` / `…HairlineDividerColor`,
`BackgroundGradientTopColor`/`…BottomColor`, plus per-feature colours
(`AddSpacePlus*Color`, `DocumentPiP*Color`, `ShareCard*Color`, `ToastColor`).

Fonts are shipped in `Resources/Fonts` (`ATSApplicationFontsPath`); the app uses SF Symbols
throughout (every command carries one).

## 8. Immediate next steps

1. **Decide the engine** (§1). This gates everything.
2. Scaffold `EngineBridge` with a protocol + one concrete backend; prove load/navigate/close.
3. Define `SidebarItem` as an enum, `Space`, `Window`, `Profile`; persist via a `Storable*`
   layer with a schema version.
4. Stand up the `Command` registry and wire menu + shortcuts + omnibox to it.
5. Build P0, then Spaces/SplitView.
6. Extract more from Arc as needed — a **Ghidra 12.1.4 provider is already wired up**
   (`. re/ghidra-env.sh`; see `re/REPORT.md` §7 for the bring-up, including the
   from-source arm64 decompiler build). Use `rea decompile re/thin/Arc.arm64 --snapshot
   re/arc.snapshot --procedure <selector>`. The ranked list of what to decompile, mapped to
   the features above, is in [`re/DECOMPILE-TARGETS.md`](re/DECOMPILE-TARGETS.md) —
   top three: `rankCommandBar:candidates:completion:`,
   `boostIDE:didRequestExecuteCommand:jsonString:`, and the space-theme colour derivation.
