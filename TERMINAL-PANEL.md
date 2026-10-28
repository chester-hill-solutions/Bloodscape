# crab-browser — an in-browser terminal (investigation)

**What this is.** An investigation, not a decision record. It exists to answer one question
— *"could we put a terminal emulator in the browser?"* — with the parts that are **measured**
separated from the parts that are **not yet**, in the same way the rest of this repo separates them.
Nothing here is scheduled; the slices at the end are a proposal, and `PIPELINE.md` is still the queue.

**Scope, fixed by two answers up front.** "Terminal emulator in the browser" is at least four
different projects (a local shell panel; a web terminal in a tab; a TUI over the agent surface; an
engine test). This investigation is the **first**: a **native shell panel inside CrabScape**, built on
the Swift/AppKit chrome. And the audience is the **person first**, with an **agent path only behind
explicit approval** — never the reverse, and never by default. Those two choices decide almost
everything below, so they are stated before the reasoning rather than implied by it.

---

## Summary

- **It is feasible, and it is not primarily a rendering problem.** A terminal is a solved component
  (SwiftTerm is MIT, pure Swift, AppKit-native). The hard part, in *this* repo, is that a shell is the
  largest capability the app would ever hold — larger than the whole agent surface — so the work is
  mostly boundary work, not terminal work.
- **One hard gate, measured: the toolchain.** Current SwiftTerm (v1.99.1 / `main`) declares
  `swift-tools-version:6.2` and uses package **traits**. This machine is **Swift 6.0.3 / Xcode 16.2**,
  so that manifest **cannot be built here**. There are three ways out (§2), and the choice gates every
  slice — and the "just update Xcode" one is **not a one-line change on this machine**: Xcode 26 needs
  macOS 15.6+, this box is on **macOS 14.5**, and it has **18 GiB free**. See §2.
- **The placement recommendation is a bottom dock, not a pane, for the first cut.** A pane in this
  model *shows a sidebar item*, and every sidebar item kind is a web page or a document; a terminal has
  no URL. Making it a pane is a `SidebarItemContent` case plus a **schema v5** migration plus an
  exhaustive-`switch` sweep. A dock needs none of that and is reversible (§1).
- **The safety design is the product.** The person gets a shell. The agent gets, at most, **its own**
  terminal behind L3 — the new `AGENT-SURFACE.md` §13 request card *is* the prompt — and **never the
  person's buffer**. And the sharpest fact in this document: **whoever holds the terminal holds a
  superset of the agent's powers**, because `crab` and the tier-1 socket are both reachable from it
  (§4).
- **T0 passed, measured on this machine.** The pinned SwiftTerm **1.20.0 builds clean** on Swift 6.0.3 /
  Xcode 16.2 (51 s, no warnings) and **renders a live PTY** — so option 2 works here and the toolchain
  upgrade is **not** needed for this feature (§2). Two findings fell out of it: a **non-login** shell gets
  **no Homebrew** on `PATH`, a **login** shell does, and `$SHELL` arrives **empty** (§3). The rest of §7
  is still owed.

---

## 1. Where it lives: dock, pane, or a terminal space?

Three placements are possible, and the model decides between them rather than taste.

| Placement | What it means in this model | Cost | Verdict |
|---|---|---|---|
| **Bottom dock** (chrome) | A panel under the panes, like `AgentSessionBar`, toggled by a command. Not stored in the workspace. | A command + a view + a `@Observable` flag. No schema work. | **Recommended first cut.** |
| **A pane** | A terminal is *shown in the split*, resizable, one of the space's panes. | A new `SidebarItemContent` case (`.terminal`), so every exhaustive `switch` over it is touched; a **schema v5**; the identity strip, `widthMode`, archive, agent-tab and pane verbs all assume a *page*. | Later, if terminals should be addressable/archivable like tabs. |
| **A terminal "space"** | A separate space whose content is a shell. | Spaces own *profiles* and *pages*; a shell has neither. Would fight the model. | Refused. |

The dock wins for a reason worth stating plainly: **a pane is defined by the item it shows**, and the
item owns a URL (`ContentPane.itemID` → `SidebarItem.url`). `EngineWebView`'s factory is allowed to
return `nil` for a non-page item and shows *"Nothing to render here yet"* — so a terminal *could* live
in a pane, but it would be the one pane kind with no address, no favicon, no archive entry and no
engine tab, and every code path that says "the active item's URL" would have a hole it does not have
today. A dock is the smaller, reversible slice (`PIPELINE.md` §rules: cheap-and-certain first).

Two consequences of the dock choice, both deliberate:

- The terminal is **not persisted as a tab**. Whether it is open is a session flag. If it should come
  back after a relaunch, that is one field in `BrowserSettings` (`TERMINAL-PANEL` → persisted bool), not
  a workspace schema change — the same cheap path `isSidebarVisible` did not need.
- The terminal **is not addressable by the agent surface by tab id**. Its handle, if the agent ever
  gets one, is its own (a `terminal_id`), which is the honest shape given it is not a `SidebarItem`.

---

## 2. The dependency, and the toolchain gate

**The component.** [`SwiftTerm`](https://github.com/migueldeicaza/SwiftTerm) (Miguel de Icaza, MIT) is
the obvious fit: a VT100/Xterm emulator with a **`LocalProcessTerminalView`** — an `NSView` that owns a
Unix pseudo-terminal and runs a command — which is exactly the "panel" shape here, and it is used in
shipping SSH clients (Secure Shellfish, La Terminal, CodeEdit). It is the same shape as `EngineWebView`:
an AppKit view we host in SwiftUI, behind which the real work happens.

**The gate, measured on this machine (not recalled):**

| Fact | Value | How |
|---|---|---|
| Toolchain | **Swift 6.0.3 / Xcode 16.2** | `swift --version`, `xcodebuild -version` |
| Host OS | **macOS 14.5 (Sonoma)**, M1 Pro, **18 GiB free** (data volume 96% full) | `sw_vers`, `df -h /System/Volumes/Data` |
| Xcode 26 requires | **macOS 15.6+** | Apple's SDK/system requirements |
| Only OS upgrade offered here | **macOS 27.0.1** (14.5 GB) | `softwareupdate --list` |
| SwiftTerm `main` manifest | `swift-tools-version:6.2`, `swiftLanguageModes: [.v6]`, traits | `raw.githubusercontent.com/…/main/Package.swift` |
| SwiftTerm `v1.99.1` (newest tag) | `swift-tools-version:6.2`, traits, pulls `swift-png` | the tag's `Package.swift` |
| SwiftTerm `v1.20.0` (older tag) | `swift-tools-version:6.0`, `swiftLanguageModes: [.v5]`, no traits, no `swift-png` | the tag's `Package.swift` |

The consequence is exact: **a manifest with tools-version 6.2 cannot be built by a 6.0.3 toolchain**,
and `traits` require a 6.1+ toolchain besides. So `from: "0.1.0"`-style resolution to the newest release
**fails to build today**. Three ways out, and they are not equal:

1. **Upgrade the toolchain to Xcode 26 / Swift 6.2+.** Unblocks current SwiftTerm exactly. Cost, **measured rather than assumed — and it is large**: Xcode 26 requires **macOS 15.6+**, this machine is on **macOS 14.5**, so this is a **two-major-version OS jump to macOS 27.0.1** (14.5 GB, the only upgrade `softwareupdate` offers) *then* an Xcode 26 install — against **18 GiB of free disk**, which fits neither step. It also re-opens the CEF build (`ARCHITECTURE.md` §1): the pinned CEF 148 distribution, `swift package cef bundle`, the ad-hoc signing and the helper bundles would all want re-verifying with `./scripts/check.sh` **and** `./scripts/bundle.sh` on the new SDK. There is no forcing function: `SIGNING.md` decided no sandbox, and there is no App Store goal, so Apple's April-2026 "submissions need Xcode 26" rule does not apply. **Treat this as its own planned slice, not as a way to adopt one dependency.**
2. **Pin SwiftTerm to a 6.0-compatible release** (`.exact("1.20.0")` or `..<1.21.0`). Builds on today's
   toolchain, in language mode v5. Cost: pinned to an older release, so it misses fixes; and a
   language-mode-**v5** dependency inside a **v6** package means its AppKit views are not
   strict-concurrency-audited, so our side needs `@preconcurrency import` / `MainActor.assumeIsolated`
   where its delegates call back (§3).
3. **Vendor or reimplement.** A first-party VT parser is a large, permanent liability — the opposite of
   the "borrow the solved component" reasoning `ARCHITECTURE.md` §1 applies to the web engine. Refused.

**Recommendation:** prove option 2 in `spike/` first (a throwaway target, the repo's own established
method — *"the spike has been replaced by the actual repository structure"*), because it is the only one
that needs no project-wide toolchain change. If the pin proves too old or too data-racy, option 1 is the
honest upgrade and should be its own decision.

**T0 result — measured, and it settles the gate.** A throwaway package at `spike/terminal/`
(`Package.swift`, pinned `.exact("1.20.0")`) **builds clean**: `swift build` → *Build complete! (51.36s)*
on Swift 6.0.3 / Xcode 16.2, our `main.swift` compiled with **no warnings and no errors**. `swift package
resolve` pinned **SwiftTerm 1.20.0 + swift-argument-parser 1.8.2** (the `swift-docc-plugin` the manifest
declares was pruned as unused). Running it opened a window that **renders a live PTY**: a login `zsh`
printed its banner, its `PATH`, and a working prompt. **Option 2 is proven; option 1 is not needed for
this feature.** Two environment findings, measured rather than assumed, are in §3. (Note: `.exact` logs a
deprecation warning under this SwiftPM — cosmetic for a spike, but the main-package version range should
use the non-deprecated form.)

> **Reading the spike's evidence.** `spike/terminal/out/` is git-ignored on purpose: a whole-screen
> capture carries whatever was on the desktop. The measurement that matters — the terminal's own `PATH`,
> from a **minimal-environment** launch — is in the capture and in the `out/*.txt` files, not in this doc.

**One transitive note:** current SwiftTerm also declares `swift-png`, `swift-argument-parser` and
`swift-docc-plugin` as package dependencies. `1.20.0` pulls only `swift-argument-parser` and
`swift-docc-plugin`. SwiftPM resolves declared dependencies even when it does not build their products,
so **either pin adds packages to `Package.resolved`** and to `swift package resolve` time — worth
measuring, not assuming.

**A curiosity, stated because it is a genuinely different answer to the same question:** SwiftTerm also
builds for **WebAssembly with a web front-end**, so a *browser* terminal could be built by rendering
SwiftTerm-in-WASM inside a CEF page. That is the "terminal in a tab" reading this investigation
deliberately did not take — it needs a JS asset pipeline and a PTY bridge this repo does not have — but
it is real, and it is the one path that would make the terminal itself a web page.

---

## 3. Integration risks, grounded in the code that causes them

Each of these is a place where a naive drop-in fails, and each is named with the file that makes it so.

**The shortcut monitor will steal the terminal's keys.** `BrowserRootView` installs
`.claimApplicationShortcuts`, and `ShortcutDispatcher` claims a chord when it is *advertised by the
command registry, available right now, and modifier-bearing* — **before** AppKit dispatch, so it wins
over the view hierarchy. A terminal expects to own ⌘K (clear), ⌘F (many shells' search), ⌘C/⌘V, ⌘R,
⌘W, ⌘L. Today those are the app's. So the dispatcher needs a rule for "a terminal holds focus": either
the terminal's key set is carved out, or the terminal is given the chords it conventionally owns and the
catalogue releases them while it is focused. This is the same class of problem the repo already solved
once (a claimed chord was *also* reaching the page) and the same fix shape applies — one place decides.
**Do not ship this without deciding it: a terminal that cannot receive ⌘K is a broken terminal.**

**`⌘Z` and the first-responder rule assume a text field.** `cmd.undo`/`cmd.redo` require
`noEditableTextFocus`, which the controller reads from **AppKit's first responder** — a field editor. A
terminal view is not one, and its own line editing is not AppKit undo. This is the *same* unresolved
question as `PIPELINE.md` **S30** (a page's `<input>` is not an AppKit field editor either), arriving a
second time. Whatever S30 decides, the terminal inherits — mention it there rather than solving it twice.

**A GUI-launched app has almost no environment, so the shell needs a login shell — and this is now
measured, not assumed.** `CrabScape.app` is opened from Finder with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`
and no rc file run. T0 reproduced exactly that (a minimal-environment launch) and recorded what a shell
then sees:

| Shell the panel spawns | `PATH` it comes up with | Homebrew (`brew`, `node`, `gh`) |
|---|---|---|
| **non-login** (`zsh -c`) | `/usr/bin:/bin:/usr/sbin:/sbin` | **absent** |
| **login** (`zsh -l`) | `…/opt/homebrew/bin:/opt/homebrew/sbin:…` (plus the Python frameworks) | **present** |

So `-l` is not cosmetic — without it a person gets a shell that "cannot find" the tools they use daily.
The finding is sharper than expected because **SwiftTerm's own default environment drops `PATH`
entirely**: `Terminal.getEnvironmentVariables` whitelists `LOGNAME`, `USER`, `DISPLAY`, `LC_TYPE` and
`HOME`, and the `PATH` entry is **commented out** in the source (`Terminal.swift`), so the child's
`PATH` is whatever the shell itself establishes — which is exactly why the login shell is what fixes it.
A second, smaller finding from the same run: **`$SHELL` arrives empty** (the whitelist omits it), so the
panel should set `SHELL` explicitly for the tools that read it. And the reason this is easy to ship
broken: during development the app is usually launched from a terminal and *inherits* the developer's
full `PATH`, which hides the bug exactly when it is introduced — the class of thing `ARCHITECTURE.md`
calls out repeatedly.

**Process lifetime is ours — and T3's policy is explicit.** Nothing else in the repo manages a child
process, so the dock owns it. The mechanism is SwiftTerm's: the child is spawned with `login_tty`, so it
is a **session leader whose controlling terminal is the PTY**. Four layers follow from that:

1. **Dock closed** (⌃` again, or the ✕): SwiftUI dismantles the hosted view → `dismantleNSView` →
   `shutdown()` → `terminate()`, which closes the master fd and sends `SIGTERM` to the shell.
2. **Window closed**: the scene is torn down, so the same dismantle → `shutdown()` path runs. *(Whether
   SwiftUI actually does this is T3's open question, and the instrument below settles it.)*
3. **Quit (⌘Q)**: SwiftUI does not promise to dismantle views before the process exits, so the
   `Coordinator` observes `NSApplication.willTerminate` and calls the same idempotent `shutdown()` —
   explicitly, rather than depending on teardown order.
4. **Crash or `kill -9`**: no code of ours can run, so the guarantee is the kernel's — the master fd
   closes, and because the shell is the session leader on that terminal the kernel sends **`SIGHUP` to
   the shell and to the foreground process group**. That is what must be *measured* (T3's gate,
   `spike/tools/terminal-lifetime.sh`), not assumed: the case worth proving is a **foreground job**
   (`sleep 1000`), not an idle prompt.

One terminal exists at a time (the dock is a singleton and session-scoped), so "how many" is one.
SwiftTerm's `LocalProcessTerminalView` runs the child on a background thread and calls back on the main
actor inside a **language-mode-v5** module, so those callbacks are not strict-concurrency-audited (§2) —
which is why the `Coordinator` is `@MainActor` and nothing Sendable crosses the seam.

**Codesigning and the sandbox are *for* this, and already decided.** `SIGNING.md` decided **no App
Sandbox** (like Arc). That is what makes a real local PTY possible at all: a sandboxed app cannot freely
`fork`/`exec` a login shell. So this feature is enabled by a decision already made. The flip side is
worth writing down: the shell is a child **in the app's own TCC context**, so anything the person
approves for CrabScape (Documents, network, etc.) is reachable from the shell too — and vice versa.

**The delivery discipline applies.** `./scripts/check.sh` runs the engine seam check, the no-ambush
self-test, the build, the tests, **and the documented test count** (`scripts/test-count.sh` vs the
number in `README.md`). A new dependency and new tests move that count, so a slice that forgets
`README.md` fails the gate — which is the gate working. The engine seam itself is *not* a problem: it
forbids only `CefKit`/`CefSwiftUI`/`CCef*` imports above the seam, and SwiftTerm imports neither. Where
SwiftTerm lives is therefore a design choice: a new `TerminalKit` target (mirroring `CefEngine`'s "keep
the risky dependency in one module" shape) is cleaner than dropping it into `UI`.

---

## 4. The safety boundary — the part that decides whether this is a feature or a breach

`AGENT-SURFACE.md` §6 opens with the rule that governs everything here: *an MCP server attached to a
browser is a key to every logged-in session the user has.* A shell is not analogous to that; it is
**strictly worse**, and the reason should be stated rather than felt:

> **Whoever holds the terminal holds a superset of the agent's powers.** From a shell you can run `crab`
> (the tier-1 client), connect to the agent socket, read `agent-surface.json`, run `sqlite3` against the
> history file, `curl` the loopback port, read anything the person can read. The agent surface gates
> *verbs on a browser*; a shell is *the machine*. So the terminal's boundary cannot be "the agent
> surface, plus a terminal" — it has to be a decision about **who owns a given shell**, made before the
> first command runs, exactly as §1 of `AGENT-SURFACE.md` says safety is built *before* the first action.

**Person-first (no change to the boundary).** The person's shell is the person's. No tool reads it. No
tool writes to it. It is not enumerable by `list_*`, not reachable by `open_tab`-class verbs, and its
buffer — which will contain tokens, passwords typed at prompts, and `export`ed secrets — is exactly the
kind of thing §6's *"never expose secrets"* rule exists for. Treating it as agent-visible would be a
worse SR-class finding than any in `SECURITY-REVIEW.md`.

**The agent path, behind approval.** What the user asked for — "with approval" — maps onto machinery the
repo **already has**, which is why it is credible rather than aspirational:

| Piece | Where it already exists |
|---|---|
| A capability that is not in `readOnly` or `acting` | `SessionGrant.Capability` + `SessionGrant.mutating` |
| "Any call to this always asks the person, whatever the grant holds" | `PolicyEngine.verbsNeedingConfirmation` |
| The prompt itself, as a blocking card the person answers | `AGENT-SURFACE.md` §13, `ask_user` / `request_permission`, the `AgentSessionBar` request card |
| The answer recorded as a grant, not as a bypass | `request_permission` on approval "records the capability on the session grant" |
| A visible trace of what the agent did | the activity log + audit log; the §8 vocabulary |

The design that falls out of that table, and the one to recommend:

1. **A new capability**, e.g. `shell:exec` (raw value = contract, like every other). Classified in
   `SessionGrant.mutating` — an unclassified capability defaults to "read", which §6 calls *the dangerous
   direction to be wrong in*. **Not** in `readOnly`, not in `acting`.
2. **Placed in `verbsNeedingConfirmation`**, so the first thing any agent terminal call meets is
   `requireConfirmation` → the §13 card, regardless of grant. This is the L3 layer §12 reserves for
   irreversible verbs, and a shell is the most irreversible verb the surface could carry.
3. **The agent gets its own terminal, never the person's.** The reachable object is an *agent-owned*
   shell in the agent's own profile/space, for the same reason §6 scopes tabs to the agent's space. The
   person's dock is a different object with no agent handle at all.
4. **Per-invocation, not per-session, for the destructive half** — this is a *recommendation*, and it
   differs from `request_permission`'s per-session model: the safest reading of "with approval" for a
   shell is that **each command is approved**, because a session grant of `shell:exec` is a standing
   shell for an hour. If the command surface proves too chatty, the fallback is per-session plus the
   visible buffer, but the default should be the stricter one.
5. **The terminal makes the agent *visible*, the way the cursor ring makes a click visible.** §8's whole
   argument is that an agent's actions should be seen. An approved agent command running in a panel the
   person is watching — labelled as the agent's, not typed by the person — is the strongest form of that
   the repo could offer, and it costs nothing extra once the panel exists.

**The inconsistency is resolved, and the code was the stale side.** `PolicyEngine`'s rule-4 comment and
`PolicyDenial.confirmationRequired`'s message both said *"nothing in this pass performs it at all"*, while
`AGENT-SURFACE.md` §13 says the `requireConfirmation` branch **prompts the person** and records the
capability. Checked against the code: §13 is right — `AgentSurfaceHost.call` asks through `askPerson`,
records the approval on the grant, and only an explicit `.approved` dispatches. Both stale statements are
corrected, so the agent path would stand on machinery that exists (see §7 item 6).

---

## 5. What it is for, and what it is explicitly not

**For (the honest product case).** The repo's thesis is that a browser *should be driven*, and that the
*person's* half of that is owed. A terminal is the person's surface for the same class of power the agent
has through MCP: inspect the agent surface with `crab tools` / `crab exec`; run a dev server and then
browse `localhost` in the pane next to it; `git`, `gh`, `pnpm` without leaving the browser; read the
audit log the day something looks wrong. It is differentiating — Arc, Chrome and Dia do not have it — and
it composes with the existing split panes (server on the left, page on the right).

**Not:**

- **Not a general-purpose terminal app.** Tabs-on-tabs, tmux control, SSH profiles are iTerm2's job.
- **Not a second way to run the agent surface.** `crab` and MCP exist; the terminal may *host* a `crab`
  session, but it does not reimplement one.
- **Not agent-visible by default** (§4). This is the non-negotiable.
- **Not a pane, not a space, not persisted as a tab** in the first cut (§1).

---

## 6. Proposed slices (a proposal, not a queue)

`PIPELINE.md` remains the queue; if any of these is taken up it is added there with its ledger row.
Sizes: **T** trivial · **S** small · **M** medium · **L** large. Each names the gate it must pass.

| # | Slice | Size | Gate |
|---|---|---|---|
| **T0** | **✅ DONE.** Spike SwiftTerm under the *pinned* release, in `spike/terminal/`. **Result: builds clean (51 s), renders a live PTY, and the environment finding is measured (§3).** Option 2 proven; the main package is untouched. | S | Met: the spike's own `swift build` + a live screenshot; the recorded `$PATH`. |
| **T1** | **🟡 CODE LANDED — live check owed.** `TerminalKit` target + the dock. SwiftTerm pinned `exact: "1.20.0"`; a `LocalProcessTerminalView` in a bottom dock; `cmd.toggleTerminal` (⌃`, Page menu) toggles it; person-only, session-scoped (`isTerminalPresented`); `check-engine-seam.sh` gained a **second** seam keeping SwiftTerm to `TerminalKit`. | M | **Met:** `swift build` clean; both seams pass; the no-ambush gate passes; the README test-count gate passes (994 = 994); `TerminalToggleTests` (3 cases) pass; the dock focuses the shell on open (`TerminalContainer.viewDidMoveToWindow`). **Owed:** the live check — attempted twice and **blocked by the machine, not the code**: first a locked screen (the instrument now detects that), then a **wedged CloudDocs daemon** — `bird` is absent, `launchctl kickstart` hangs, and `NSFileManager.ubiquityIdentityToken` never returns (confirmed with a bare-Swift repro *and* a sampled stack: `cef_initialize` → `ubiquityIdentityToken` → `BRAccount` → XPC wait), so a fresh CrabScape never reaches a window. Fix: log out/in or reboot, then run `spike/tools/terminal-live.sh`. **And:** `check.sh` is fully green — the earlier `AgentActivityTests` red was a stale test bundle, not a defect (the suite passes). |
| **T2** | **✅ DONE — VS Code's shape.** With the terminal focused the app releases **control-only** chords to the shell and keeps every ⌘-chord (⌘K/⌘L/⌘F stay the app's). `TerminalKeySet` (UI) names the one exception, ⌃` (the dock's own toggle); `CommandContext.hasTerminalFocus` is read from `TerminalFocus.marker` — an identifier, so the dispatcher still never imports SwiftTerm. | S | **Met:** `TerminalKeySetTests` (5 cases) pins the rule *and* the catalogue fact; the dead-shortcut guard and the sheet↔dispatcher agreement test still pass. **Named trade:** ⌃⇥/⌃⇧⇥ (tab cycling) are suspended while the terminal is focused — one line in `TerminalKeySet` to reverse. **Owed:** the live key-path measurement (a real press through a real window). |
| **T3** | **🟡 POLICY WRITTEN — measurement owed.** Lifetime is the PTY (§3): dock close / window close → `dismantleNSView` → `shutdown()`; quit (⌘Q) → an explicit `NSApplication.willTerminate` observer calling the same `shutdown()`; crash / `kill -9` → the kernel (`login_tty` makes the shell the session leader, so the master close hangs up the shell *and its foreground job*). `shutdown()` is idempotent. One terminal at a time. | S | **Met:** the policy is in §3 and `spike/tools/terminal-lifetime.sh` measures all three exit paths with a **foreground `sleep 1000`** (an idle prompt would hide the real orphan). **Owed:** running it — blocked by the same environmental hang (see T1: CloudDocs/`bird` wedged, so no fresh CEF process starts). **Expected risk it settles:** whether closing the *window* actually dismantles the SwiftUI scene (if not, the shell survives until quit, and the fix is a `willClose` hook). |
| **T4** | **The agent path, if taken: `shell:exec` + the L3 card + an agent-owned terminal.** Only after §4's doc-drift check. | L | `PolicyEngineTests` (`.shell:exec` never `.allow`), a live `crab exec` held by a request card and approved, and the person's shell provably **not** addressable. |
| **T5** | **Persistence of the open flag** (one `BrowserSettings` field) — only if wanted. | T | Settings round-trip test; relaunch live check. |

**Order is the argument:** T0 de-risks the one hard gate; T1 is the smallest thing a person can use; T2
and T3 are the two ways T1 ships *broken* if skipped; T4 is the boundary and nothing before it depends on
it; T5 is optional. Nothing here should start at T4.

---

## 7. What must be measured before any of this is believed

Every claim above that is not marked *measured* is a hypothesis. This is the list that makes the doc worth
trusting:

1. **`swift build` of the pinned SwiftTerm on Xcode 16.2** — **done (T0): builds clean, renders a live
   PTY.** The toolchain gate is settled in option 2's favour.
2. **The shell's environment** — **done (T0): a non-login shell has no Homebrew, a login shell does, and
   `$SHELL` arrives empty.** See §3.
3. **The key path** — with the terminal focused, does an advertised ⌘-chord reach the app, the terminal,
   or both? This is the exact measurement the repo made once before for pages; repeat it. — **Decided and
   pinned (T2); the live measurement is owed.** The shape is VS Code's: ⌘-chords stay the app's
   (⌘K/⌘L/⌘F/⌘R/⌘Z), control-only chords go to the shell, and ⌃` is the exception. `TerminalKeySetTests`
   pins the decision; what is still owed is a real press through a real window.
4. **Lifetime** — `ps` for stray `zsh` after closing the dock, closing the window, and `pkill -9`. —
   **Instrument written (T3), measurement owed:** `spike/tools/terminal-lifetime.sh` runs all three
   paths in throwaway instances and fails if the shell **or a foreground `sleep 1000`** survives.
5. **Concurrency** — does the pinned (v5) SwiftTerm's delegate path trip Swift 6 warnings/crashes inside
   our v6 code? Run with the app's normal warning stream observed. — **Partly measured (T1): it compiles
   clean.** `TerminalKit` is v6 mode, imports the v5 SwiftTerm, and `swift build` emits **no** warnings
   from it — `@preconcurrency` was not needed. Whether its delegate path complains *at runtime* is owed
   with the live check.
6. **Whether §13's confirmation branch actually prompts today** — the doc/code drift in §4. — **Settled:
   it does.** `AgentSurfaceHost.call`'s `.requireConfirmation` branch calls `askPerson(...)`, records an
   approval on the session grant, and only then dispatches; a denial/cancel throws. So
   `AGENT-SURFACE.md` §13 was right and the **two stale statements were in `PolicyEngine`** (its rule-4
   comment and `PolicyDenial.confirmationRequired`'s message) — both corrected. The L3 machinery T4
   would stand on is real, not aspirational.
7. **`swift package resolve` time and `Package.resolved` delta** for the chosen pin.

---

## Appendix — evidence for this document

- **Read, in full or in the cited part:** `README.md`, `ARCHITECTURE.md` (§1, §3, §5–6),
  `AGENT-SURFACE.md` (§6, §9, §13), `SIGNING.md`, `PIPELINE.md`;
  `Sources/BaseKit/{SidebarItem,Window,Settings,CommandCatalog,WorkspaceStore}.swift`;
  `Sources/AgentSurface/{PolicyEngine,SessionGrant}.swift`;
  `Sources/Features/{BrowserRootView,AgentSessionBar}.swift`; `Sources/UI/EngineWebView.swift`;
  `scripts/{check,check-engine-seam,check-no-ambush}.sh`.
- **Measured on this machine:** `swift --version` → 6.0.3; `xcodebuild -version` → 16.2; `sw_vers` →
  macOS 14.5 (Sonoma), M1 Pro; `df -h /System/Volumes/Data` → 18 GiB free (96% full);
  `softwareupdate --list` → the only OS upgrade offered is macOS 27.0.1; SwiftTerm `main` / `v1.99.1`
  → tools-version 6.2; SwiftTerm `v1.20.0` → tools-version 6.0; no `forkpty`/`openpty`/`Process(`/
  `NSTask` anywhere in `Sources/`. Xcode 26's macOS 15.6+ requirement is Apple's published SDK/system
  requirements, not a local measurement.
- **Not measured, and flagged as such:** the pinned build itself, the shell's environment, the key
  behaviour, process lifetime, and whether §13's confirmation branch is live. All in §7.
- **T0 (the spike), measured:** `spike/terminal/` pinned `.exact("1.20.0")` → `swift package resolve`
  pinned SwiftTerm 1.20.0 + swift-argument-parser 1.8.2; `swift build` → *Build complete! (51.36s)*, no
  warnings in `TermSpike`; a window opened a live PTY rendering a login `zsh` prompt. Environment, under
  a minimal-environment launch: non-login `PATH=/usr/bin:/bin:/usr/sbin:/sbin` (no Homebrew), login
  `PATH=…/opt/homebrew/bin:…` (Homebrew present), `$SHELL` empty. `Terminal.getEnvironmentVariables`
  omits `PATH` (read from `Sources/SwiftTerm/Terminal.swift`).
