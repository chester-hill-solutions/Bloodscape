# crab-browser

**The application is called CrabScape.** Only the app is renamed: the repository, the SwiftPM
targets, the Application Support directory and the `CRAB_*` environment variables keep their original
names deliberately, so `pkill -9 -f CrabApp`, AppleScript's process name, and every path in these
docs stay correct.

A macOS browser built so that **agents can drive it safely** — not a browser with an automation
bolt-on, but one where the agent surface and the safety boundary were designed into the structure
before the first feature.

Status: it runs, it is testable, and an external agent has driven it for an hour against a live
authenticated web app. It is not shippable — see [Open decisions](#open-decisions-and-blockers).

---

## What this is

A web browser for macOS. You use it like a browser. Separately, a program you already run on the
same machine — Claude, Cursor, Codex, a script — can ask it to do things: list the open tabs, read a
page, later navigate and click. That second half is what this project is actually about.

The reason it is a new browser rather than a plugin for an existing one is that the interesting part
isn't the features, it's the **boundary**: letting a program you trust drive a browser that holds
every login you have.

## Why

Three bets, each of which is checkable rather than aspirational:

1. **Browsers are about to be driven, and the winners will be legible.** Today an agent driving a
   browser is a mass of brittle CSS selectors and screenshots. The browser that exposes its own
   structure — windows, spaces, tabs, pages — as a stable, addressable interface is the one agents
   work reliably against. Our whole domain model exists to make that addressable.

2. **The engine decision must stay reversible.** The browser is built on CEF (embedded Chromium) for
   **CDP and web-compat parity** — and deliberately *not* for extensions: the Wave 2 spike found CEF's
   extension API **absent from the pinned distribution entirely**, which is a correction `ARCHITECTURE.md`
   §1 carries rather than hides. That choice is quarantined behind a seam, and **a script fails the build if
   any code above the seam so much as imports CEF** (`scripts/check-engine-seam.sh`). Swapping engines later
   is a backend change, not a rewrite. That constraint has already paid for itself: the entire agent surface
   landed without touching the engine.

3. **Safety is not a hardening pass.** An agent attached to a browser is a key to every session the
   user is logged into. So the authorization boundary is being built *before* the first action an
   agent can take, not after. The reasoning, and the layering, are written down in
   [`AGENT-SURFACE.md`](AGENT-SURFACE.md).

## Where the design came from

Not from taste — from taking apart Arc.app and reading what it actually does
([`re/REPORT.md`](re/REPORT.md)). Arc turned out to contain 7,774 Swift types, 48 feature bundles,
210 commands, and — decisively — machinery that exists for no human purpose: an accessibility-tree
addressing scheme, a distilled-DOM provider, and a typed DevTools command/event protocol. That is
where the addressing model, the tool catalogue and the "browser-level vs page-level, two surfaces"
split came from. The evidence is in the repo.

## Status today

| Area | State |
|---|---|
| **Runs as a browser** | Sidebar with three tiers, omnibox, **n** panes (no fixed limit), a split that runs side by side or stacked (the arrangement is per space and persists), **spaces as separate instances** — their own tabs *and* their own panes, so switching one swaps the content, not just the list — per-pane width (contain, or a fixed 1024/1280/1440 px viewport with a horizontal scrollbar), archive ("close ≠ quit"), session restore, history, downloads, settings |
| **Verified by using it**, not by reading code | Session restore across a relaunch · a real 1 MB download recorded complete with our own destination · undo/redo with the archive unchanged · ad/tracker filtering that reports every block · `⌘L`, the search-engine setting, and the settings surviving a relaunch |
| **Agent surface (MCP)** | Read-only tools over stdio; the **acting** verbs (`open_tab`, `navigate`, `close_tab`, `pin_tab`, `move_tab`) and the **read** verb (`get_page_text`, the page's own rendered text) over **both** stdio and a loopback port that requires a token. Every result is tagged by provenance |
| **Events** | `GET /mcp` opens a server-to-client **stream** (`text/event-stream`), so an agent acts and then *waits* instead of polling: `tab_created`, `tab_closed`, `navigation_started`, `navigation_finished`, `load_failed` (which says whether it was a *refusal* or a *failure*), `title_changed`, `download_started`, `space_changed`, `agent_action_completed`. Scoped to the agent's profile and carried on the same authorization boundary as the tools |
| **Blocking waits** | `wait_for_navigation` — waits for a tab to settle and returns **evidence** (url, title, `is_loading`, `timed_out`, a timestamp), not a bare boolean. This is what gives a **stdio** client the act loop: the loopback port can be *told* an event, stdio cannot, so for that client a blocking call is the only way to "navigate and wait" |
| **Authorization boundary** | **Enforced on both transports**: a deterministic policy engine, per-session capability grants, and an append-only audit log. The four non-negotiables (loopback-only, token required, no CORS header, no chunked bodies) were verified with raw requests against a running build |
| **DevTools (CDP)** | **Off by default** and opt-in. Playwright and Puppeteer connect when it is on; an external agent did exactly that for an hour |
| **Delivery discipline** | `./scripts/check.sh` → **904 tests (641 XCTest + 263 swift-testing), all gates pass**. Nothing ships without it. The count is derived by `./scripts/test-count.sh`, and `check.sh` compares it against the number stated at the bottom of this file |

**Not built yet, and deliberately recorded rather than implied:** there is no multi-window (so `⌘N` is
disabled) and no permission prompts. Find in page **has** landed (`⌘F` / `⌘G` / `⇧⌘G`) — with **no match
count**, because the engine kit exposes no find-result callback, and a fabricated "2 of 7" would be worse
than none. An agent can read a page
(`get_page_text` returns what the page renders, labelled `pageContent`), and can **wait** rather than
poll — by subscribing to the event stream, or with `wait_for_navigation` for a client that has no
stream. `wait_for_selector` / `wait_for_load_state` have since landed — with a vocabulary of only the two
states the engine actually reports (`settled`, `loading`), and the richer ones **refused rather than faked**.
The last two events landed with the surfaces that give them meaning (`title_changed`, `download_started`), so the
event vocabulary of `AGENT-SURFACE.md` §5 is now **complete**; `agent_action_completed` had already landed with
the acting verbs and the visible cursor. The agent's **read family** has begun: `get_distilled_dom`
returns a page's
title, language, headings and links, on the console channel `get_page_text` proved — and
`get_element_handles` returns the page's addressable elements (role, text and a box) as handles that are
stable only while the DOM is, so an agent can **find** what to act on — and `click` acts on them with **real
input events** through Chromium's own input pipeline, which is what makes this competitive with Playwright
rather than a script pretending to be a person. **`click` is now measured in a live page**: the page's own
handler reports `isTrusted === true`, and an agent cannot act on a tab that is not being displayed. **`type_text`
is served now, and it types**: it used to report success while delivering nothing, and it stayed out of
`tools/list` until a live run proved otherwise — on a scratch instance the fixture reported `value=hello` with
the full trusted keystroke sequence (`keydown → keypress → beforeinput → input → keyup`) landing on its field,
through the window's own delivery of an `NSEvent` (the route a real keystroke takes). See `HANDOVER.md` §4.N.

## Try it

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

./scripts/check.sh                      # engine seam + build + 960 tests

./scripts/bundle.sh                     # builds dist/CrabScape.app, names it, icons it
open dist/CrabScape.app
```

`scripts/bundle.sh` is a wrapper rather than a copy-paste of `swift package cef bundle` because the
icon has to be applied **after** the bundler signs the app, and the bundle then has to be re-signed.
Editing a signed bundle invalidates its seal, and the symptom — "CrabApp is damaged and can't be
opened" — does not point back at the missing step.

Everything it persists lives in `~/Library/Application Support/crab-browser/` — deleting
`workspace.json` gives you a fresh start. (A single launch can be pointed elsewhere with
`CRAB_SUPPORT_DIR`; that exists so a risky check can run against a copy, not for daily use.)

**To let an agent drive it:**

```sh
swift build --product crab-mcp
# your agent runs .build/debug/crab-mcp and speaks MCP over stdio; it reads
# ~/Library/Application Support/crab-browser/agent-surface.json to find the browser
```

**To drive it from a shell:**

```sh
./scripts/install-cli.sh                  # links crab + crab-mcp into ~/.local/bin
crab mcp                                  # print an mcp.json fragment for your agent
crab tools                                # list the tool catalogue
crab exec list_windows                    # one tool call
crab exec get_tab tab_id=si_… --json
crab repl                                 # interactive tool calls
```

`crab` is a client of the same socket and MCP surface an agent uses; it ships no model and makes no
decisions. Point your own agent at `crab-mcp` (stdio) or at the tier-2 port, and use `crab` when you
want to inspect or script a call.

**To let an agent reach it over a port** (tier 2 — a token is required):

```sh
CRAB_AGENT_HTTP=1 open dist/CrabScape.app
# the address is published to agent-surface.json as agentHTTPAddress/agentHTTPPort;
# the token is shown once in Settings → Agent access, and is never written to disk
```

The listener binds `127.0.0.1` only, off by default, and says so in the status bar while it is on —
with a live client count and a switch that ends every session and revokes the token.

**To let Playwright or Puppeteer drive it** (unauthenticated — see below):

```sh
CRAB_CDP=1 open dist/CrabScape.app
# the port is published to ~/Library/Application Support/crab-browser/DevToolsActivePort
```

## How it is structured

The dependency graph *is* the architecture, and it is enforced rather than documented:

```
EngineBridge   the seam. No CEF, no product logic. Keeps the engine swap a backend change.
BaseKit        the domain: spaces, tabs, archive, history, downloads, commands, undo
UI             design system + the AppKit bridges
Features       the product surfaces
AgentSurface   MCP tools, policy, audit. Only the executables depend on it, so it can be removed
CefEngine      the ONLY module that may import CEF
CrabApp        composition root — the one place that picks an engine
```

There is one command to run before believing anything:

```sh
./scripts/check.sh      # fails if anything above the seam imports CEF; then builds; then tests
```

## The docs

| File | What it holds |
|---|---|
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | The engine decision and its rationale, the domain model, and an **as-built** note per milestone |
| [`AGENT-SURFACE.md`](AGENT-SURFACE.md) | The agent contract: locked decisions, the tool catalogue, the transport tiers, and the safety model |
| [`ROADMAP.md`](ROADMAP.md) | Milestones M0–M7, what is done, what is a known gap, and the blockers |
| [`PIPELINE.md`](PIPELINE.md) | The **executable queue**: the remaining work as ordered, gated slices — and the ledger each slice deletes a row from |
| [`HANDOVER.md`](HANDOVER.md) | **Handover + engineering plan**: how to run it, the invariants, the complete inventory of what is left *by area*, the risks, and the open decisions |
| [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md) | A second pair of eyes on the agent boundary: what held, and the two High findings still open (SR-1, SR-2) |
| [`FIELD-NOTES.md`](FIELD-NOTES.md) | An hour of an external agent actually using it, including three things that cost real time and one measured security finding |
| [`SIGNING.md`](SIGNING.md) | The signing blocker and the entitlement decisions |
| [`re/REPORT.md`](re/REPORT.md) | The Arc.app reverse-engineering report |

## Open decisions and blockers

1. **Signing.** This machine has **no valid codesigning identity**, so the app cannot be sandboxed,
   cannot use the real keychain, and cannot be distributed. The team and the account role are settled;
   it is a two-minute certificate step with a long tail. Decided and since done, deliberately ordered
   first: a real **bundle identifier** — `com.chesterhillsolutions.crabscape`, in
   `Sources/CrabApp/cefapp.json` (it used to be the plugin default, `com.cefswift.crabapp`) — before the
   certificate work, because changing it later invalidates keychain
   groups and passkeys. Everything downstream — sandboxing, persistent keychain grants, shipping — is
   waiting on it.
2. **The vanishing window is closed, with one loose end left honestly recorded.** Two mechanisms were
   reproduced and each fixed by measurement: *closing a tab* tore down the window CEF was hosting
   (`CefEngineTab.close` now detaches the view before closing it), and *⌃⌘F* destroyed the window
   irrecoverably — and macOS persisted that state, so every later launch came up windowless. The
   window is now deliberately non-fullscreenable, so neither our menu item nor SwiftUI's can reach it.
   A **third** occurrence was seen once and is still unexplained: 35 s with no window, then it returned
   on its own. All of it is written up in `ROADMAP.md`.
3. **A decision that is genuinely open:** what an agent is allowed to do to a *page*, versus to the
   browser. The policy engine and grants are in; the confirmation step for irreversible actions is
   specified but not built, and it should stay that way until there is a verb that needs it.

## A note on how this is written

The docs in here say "unverified" a lot, and that is deliberate. Every substantive claim is paired
with how it was checked, and things that were *not* checked say so. Several genuine defects were
found only by running the thing and looking — a duplicate Undo menu, a dead `⌘L`, three settings
that persisted but nothing read, and a published address that nothing was listening on — and each
one is recorded with the reasoning rather than quietly fixed. A browser that silently drives the
wrong process, or lies about what it can do, is worse than one that admits the gap.
