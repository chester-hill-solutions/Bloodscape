# Shell on the browser core

**Date:** 2026-11-18 (reconciled 2026-11-23). **Status:** in progress — S1a, S1b, S2, S3a and
S3b are done on `main`; S3 rest, S4 and S5 remain. **Milestone:** R9 in
[MASTER-PLAN.md](../MASTER-PLAN.md).

## The shape

One browser core, two engines, one shell.

```
                 ┌────────────────────────────┐
                 │        crab-browser-core   │  tabs, navigation, frames,
                 │  BrowserCore (trait)       │  perception, actions, downloads
                 └───────┬────────────┬───────┘
                         │            │
             CEF adapter │            │ Chromium/CDP adapter
             (desktop)   │            │ (headless VM)
                         │            │
        ┌────────────────┴───┐   ┌────┴─────────────────┐
        │ Rune shell (desktop)│   │ agent endpoint + VM  │
        │ Harbour UI          │   │ headless service     │
        └─────────────────────┘   └──────────────────────┘
```

The **core** owns browser state and effects: tabs, navigation, rendered frames,
DOM/text/handles, actions, screenshots, downloads, dialogs and resource caps. It
has no Rune, AppKit or MCP types.

The **agent endpoint** is one consumer of the core: policy, grants, sessions,
audit and the 69-descriptor wire. The **shell** is the other: windows, tabs,
spaces/folders, omnibox, settings, approvals, history/bookmarks/downloads and
accessibility. The shell never drives the agent wire, and the agent never drives
the shell.

## Engines

- **CEF native (desktop)** — keeps the current windowed rendering, native input
  and performance. The Rune shell keeps a native CEF view, not a screencast.
- **Chromium headless (VM/remote)** — already implemented in `crab-headless`.
  The shell can display frames from a local or remote core through the frame
  surface.

A shell connected to a remote headless core renders `Page.startScreencast` (or
periodic screenshots for a static view) and sends input through the core. A
local desktop shell uses the CEF native adapter and is not forced through a
screencast. Both implement the same `BrowserCore` trait, so the Harbour UI code
does not branch on engine except at the frame attachment point.

## Why this boundary

- **One state owner.** Tabs and browser state are not duplicated between the UI
  and the agent service.
- **No UI on the agent wire.** The MCP contract stays a safety boundary; the
  shell gets a different, richer control surface for frames, approvals and
  downloads.
- **VM and desktop share behavior.** A bug fixed in the core is fixed for both.
- **CEF stays honest.** The desktop does not regress to screencast latency to
  satisfy an architecture diagram; the headless engine is used where it is
  actually better.

## Sequence

| Slice | Work | Exit |
|---|---|---|
| **S1a** | Extract `crab-browser-core` from `crab-headless`: the CDP client, tab/frame/perception/action engine, downloads/uploads, screenshots and event rings move into the library. `crab-headless` keeps the MCP provider adapter and CLI. | The binary builds on the library; smoke/eval/transfer/frame checks pass. **Done 2026-11-18.** |
| **S1b** | Remove `crab-agent`/MCP types from the core: move the `BrowserProvider` implementation, tool parsing, waits and reads context into a thin `crab-headless` adapter; add the engine-agnostic `BrowserCore` trait. | Core builds without `crab-agent`; the agent provider is a thin adapter; the shell can consume the core. **Done 2026-11-18.** |
| **S2 — done 2026-11-17** | Add a CEF adapter behind `BrowserCore`. Keep the existing windowed view and native input; move tab/navigation/perception/action state behind the core. | The same tab/action journey passes through the CEF adapter and the headless adapter. **Done:** `crab-cef-core` implements the trait over `CefRuntime` (tabs, navigate, page text, handles, click, screenshot, close), and `crab-browser-core::journey` is the shared script both engines run. Receipts: headless `own` mode and CEF `adopt` mode both `ok=true`; see "Evidence" below. |
| **S3 — in progress** | Move the Rune shell onto the core: one frame surface (native CEF view or headless frames), tab/space/folder operations, omnibox, focus/drafts. Apply the 2026-11-18 glassy/saccharine material pass (thin tinted translucency, gumdrop chrome, rubbery press; page content opaque). | The shell browses through the core with no direct engine calls outside the adapter. **S3a done 2026-11-17:** navigate, back, forward, reload and close go through `BrowserCore` (`with_browser_core` in `crab-app`), and the shared journey now proves back/forward on both engines. Still direct, with reasons: browser creation (profile-aware), resize/focus/find/dialogs/downloads (window chrome), and the agent interaction path. **S3b (page surface) done 2026-11-17:** `crab-app/src/page_surface.rs` owns the native page slot, its resize-on-layout and the parking that keeps a covered page from painting over a Rune surface. The `Frames` variant (headless/remote pixels) is deliberately not built yet: it has no producer until S5, and a `Pixels` branch with no feed is speculative code. |
| **S4** | Shell-owned surfaces on core data: approvals, downloads, history/bookmarks, settings, recovery. The agent endpoint reads/writes the same core state but keeps its own authority checks. | A person can approve a headless action, inspect a download and recover a session; the agent sees consistent state. |
| **S5** | Remote shell: authenticated local/remote control channel for frames, input and shell data; the VM core can be driven by a desktop shell. | A shell on one machine drives a core on a VM with the same UI behavior and no agent-wire access. |

## Evidence: the shared journey

`crab-browser-core::journey::run` drives any `BrowserCore` through
open → navigate → read → handles → click → read → screenshot → close against a
self-contained `data:` page whose title changes when the button is pressed, so a
click is proven rather than assumed.

```sh
# headless Chromium (own mode: opens and closes its tab)
rust/target/debug/crab-headless --journey --support-dir /tmp/crab-journey

# windowed CEF (adopt mode): RETIRED in R10 OSR-8. The windowed adapter lost its
# scripted page-action transport with CDP; the desktop path is the OSR agent
# provider, and only the headless engine runs this journey now.
```

Both print the same receipt shape. 2026-11-17 results:

| Engine | Mode | text | handles | click | re-read | screenshot | close |
|---|---|---|---|---|---|---|---|
| headless Chromium | own | 28 B | 1 | `eh_1` | title `Pressed` | 900×563 PNG | `gone: true` |
| CEF 150 | adopt | 28 B | 1 | `eh_mwktusiwj6b3zjzefds_1` | title `Pressed` | 786×792 PNG | shell-owned |

The CEF engine owns its window, so the journey adopts the displayed tab instead
of opening one; `open_tab` is reported with `adopted: true` and `close_tab` is
replaced by an `adopt` step. That is the shell boundary, not a gap in the
journey: S3 moves the shell's own tab creation onto the adapter.

## Shell surfaces to reuse

The Harbour work already has the right pieces; they move behind the core rather
than get rebuilt:

- rail, context sidebar, Spaces/Folders, tab rename/pin/move, settings, profiles,
  Library (history/bookmarks/downloads), approval sheet, agent activity/pause/end.
- The `ui`/`harbour` kits and the hill-climb evidence stay as the shell's visual
  baseline.

## Non-goals

- No UI on the MCP socket.
- No second state owner or hidden Swift bridge.
- No forced screencast for the desktop CEF path.
- No claim that headless and CEF are pixel- or performance-identical; parity is
  behavioral, measured per journey.
