# Shell on the browser core

**Date:** 2026-11-18. **Status:** design, starts after the headless bar in
[.plan/headless-linux.md](headless-linux.md). **Milestone:** R9 in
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
| **S2 — next** | Add a CEF adapter behind `BrowserCore`. Keep the existing windowed view and native input; move tab/navigation/perception/action state behind the core. | The same tab/action journey passes through the CEF adapter and the headless adapter. |
| **S3** | Move the Rune shell onto the core: one frame surface (native CEF view or headless frames), tab/space/folder operations, omnibox, focus/drafts. Apply the 2026-11-18 glassy/saccharine material pass (thin tinted translucency, gumdrop chrome, rubbery press; page content opaque). | The shell browses through the core with no direct engine calls outside the adapter. |
| **S4** | Shell-owned surfaces on core data: approvals, downloads, history/bookmarks, settings, recovery. The agent endpoint reads/writes the same core state but keeps its own authority checks. | A person can approve a headless action, inspect a download and recover a session; the agent sees consistent state. |
| **S5** | Remote shell: authenticated local/remote control channel for frames, input and shell data; the VM core can be driven by a desktop shell. | A shell on one machine drives a core on a VM with the same UI behavior and no agent-wire access. |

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
