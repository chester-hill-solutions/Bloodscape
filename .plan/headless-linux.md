# Headless Linux browser for VM delivery

**Date:** 2026-11-18 (reconciled 2026-11-23). **Status:** v1 bar met and merged on `main`;
hardened OCI container built and verified on Linux arm64 and the user's x86_64 Ubuntu host
(28 tools, `--probe` ok).
**Owner:** R8 in [MASTER-PLAN.md](../MASTER-PLAN.md) (sole schedule).

## Decision

Ship a **display-less Linux x86_64 browser service** in an OCI image. It uses
**headless Chromium over the DevTools pipe** (`--remote-debugging-pipe`) and exposes the
existing CrabScape own-tab agent contract over a Unix socket. It is a separate deployment
backend from the desktop CEF/Rune product: the wire contract, policy, grants, audit format
and tool catalogue are shared; UI features and full desktop parity are not claimed.

Why not CEF OSR now: porting the AppKit/CEF host to Linux off-screen rendering is a
multi-week platform project. The VM deliverable needs to ship sooner, and Chromium's
headless mode already provides real rendered pixels, layouts, fonts and screenshots
without a display server. The desktop product keeps one engine (CEF); the headless
service is an explicit second backend, not a replacement or a desktop fallback.

## Shape

```
crab-headless
  ├─ CDP pipe client (no websocket dependency)
  ├─ HeadlessProvider (implements crab_agent::BrowserProvider)
  │    ├─ read sidebar tools through crab_agent::reads
  │    ├─ open_tab / navigate / wait_for_navigation / get_page_text
  │    └─ screenshot (CDP Page.captureScreenshot, long-edge downscale)
  └─ crab_agent::ReadEndpoint::start_headless
       ├─ discovery: <support>/rust-agent-headless.json
       ├─ scope: headless-agent-browser
       └─ socket: <support>/run-<pid>/read.sock (0600)
```

The support directory is the container volume. It holds discovery, the audit log
(`rust-agent-audit.jsonl`), the Chromium profile/cache and the socket, so a client on the
VM can mount the same directory. The socket is never published on TCP in this slice.

## Implemented

- Chromium launch with `--headless=new`, a fixed 1280×800 DPR-1 viewport and a white
  background override; real PNG capture verified locally (1280×800 source, downscaled).
- Opt-in headed mode (`--headed` / `CRAB_HEADLESS_HEADED`): the image ships Xvfb and
  the entrypoint starts a 1280×900 virtual display, so a container runs a real window
  with no display server. Launch-time identity (`--locale`, `--timezone`,
  `--user-agent`, `--proxy`) keeps one conversation's clock, language and egress
  stable; the Chromium profile persists under the support directory. CI smokes both
  the headless and the headed path, the latter through `CRAB_HEADLESS_HEADED=True`.
- `capabilities` reports 28 capabilities-filtered tools (27 implemented plus
  `capabilities`).
- `get_active_context`, `get_page_text`, `open_tab`, `navigate`, `wait_for_navigation`,
  `screenshot`, `get_element_handles`, `click`, `click_at`, `fill`, `press_key`,
  `select_option`, `scroll`, `scroll_into_view`, `get_dom_outline`, `get_console`,
  `wait_for_selector`, `wait_for_content_quiet`, `close_tab`, `list_downloads`,
  `upload_file`, `list_frames` and frame-scoped `get_element_handles`/`get_dom_outline`
  are verified through the real MCP socket. The smoke fills Unicode text, appends a key, clicks a button and a
  point, selects an option, scrolls into view, reads the DOM outline/console, waits for
  delayed content, closes a tab and screenshots.
- JavaScript dialogs are dismissed automatically and surfaced in `get_console`; tab,
  fill and PNG byte caps are enforced.
- Downloads land under `<support>/downloads` and are listed by `list_downloads`.
  Uploads come from `<support>/agent-uploads`, are capped at 1 MiB, refuse symlinks and
  paths, and use the headless grant's `upload:file` capability.
- `crab-headless --once` prints page text and writes a PNG; `--check` validates
  discovery/socket and `--probe` performs an MCP initialize + capabilities handshake.
- The OCI image built and ran on Linux arm64; `--check`, `--probe` (28 tools), a
  real PNG and a named-volume agent run passed. Native x86_64 is the user's next
  spin on Ubuntu.
- `Dockerfile` (Debian + Chromium, non-root, `/data` volume, healthcheck) and a Linux CI
  job that builds the container and checks a real PNG.
- Local evidence: `python3 rust/crab-headless/smoke.py --binary … --chrome …` passes
  with 19 tools, the full action sequence and a 240×150 PNG.

## Execution workstreams

| ID | Scope | Owner | State |
|---|---|---|---|
| H1 | Frame-scoped perception and actions (`list_frames`, frame handles) | parent | done for same-origin, cross-origin and nested frames; `frame_smoke.py` passes |
| H2 | Downloads/uploads (`list_downloads`, bounded agent inbox) | parent | done; `transfer_smoke.py` passes |
| H3 | Remote transport | parent | loopback TCP bridge + SSH tunnel; refuses non-loopback binds |
| H4 | VM/container qualification | operator/CI | Hardened container built and verified on Linux arm64 and x86_64 Ubuntu host (`--check`, `--probe` 28 tools, real PNG); remaining items tracked in [MASTER-PLAN.md](../MASTER-PLAN.md) §3 R8 & [`VM.md`](../rust/crab-headless/VM.md) |
| H5 | Task eval suite beyond the smoke | delegated then parent | `eval.py` passes; 28 tools |
| S1 | Extract `crab-browser-core` and move the shell onto it | parent | design in [shell-on-core](shell-on-core.md) |

This table is a supporting breakdown; MASTER-PLAN owns order and priority.

## Headless v1 bar — met 2026-11-18

A VM can run the image, mount `/data`, and drive a real agent browser through the
socket: 28 capabilities-filtered tools, 27 implemented. Verified locally:

| Area | Evidence |
|---|---|
| Perception | page text, DOM outline, console/dialog ring, handles, frame discovery and frame-scoped outline/handles |
| Actions | click, click_at, fill, press_key, select_option, scroll, scroll_into_view in the top document and one-level same/cross-origin frames |
| Lifecycle | open/close tabs, dialogs auto-dismissed, non-blocking waits, 12-tab cap |
| Files | downloads to `<support>/downloads` + `list_downloads`; bounded `<support>/agent-uploads` + `upload_file` |
| Pixels | viewport/full-page PNG, long-edge downscale, 8 MiB cap |
| Safety | explicit interaction grant, `upload:file` only on the headless grant, sensitive origins refuse `confirmation_required`, digest audit |
| Eval | `eval.py`, `smoke.py`, `transfer_smoke.py`, `frame_smoke.py` all pass |

Explicitly outside the v1 bar: native x86_64 VM qualification (the remaining
external check), an interactive per-action approval UI (headless uses a
launch-time sensitive allowlist plus SSH transport), idle tab reclamation, and
the shell (S1–S5).

## Remaining work (owned by MASTER-PLAN.md §3 R8)

This file does not schedule work; [MASTER-PLAN.md](../MASTER-PLAN.md) §3 R8 owns the
remaining headless items (authenticated non-SSH TCP/loopback transport, idle-tab
reclamation and per-tab memory caps, systemd unit / container-vs-VM isolation note,
public GHCR package visibility, and signing off [`VM.md`](../rust/crab-headless/VM.md)'s
qualification checklist). Frame reads/actions, `--probe`, 8 MiB screenshot caps, 12-tab
caps, client limits (4 MCP / 8 TCP) and hardened arm64/x86_64 container verification are
already landed.

## Security notes

- Chromium runs with `--no-sandbox` by default because a non-root container usually has
  no user namespace. The container is the isolation boundary; `--sandbox` is available
  outside the container.
- The socket is `0600` inside a `0700` run directory. The support volume must not be
  shared with untrusted users.
- Page content is untrusted; the service keeps the existing provenance and digest-only
  audit rules. No page text is written to the audit log.
- A remote TCP transport is not shipped until it has authentication and a clear origin
  policy.
