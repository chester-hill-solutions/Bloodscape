# Rust headless extraction — historical contract reference

> **Authority update, 2026-11-15:** [MASTER-PLAN.md](../MASTER-PLAN.md) owns the complete Swift-free Rust product and R1–R7 delivery milestones. The former agent-only extraction with a retained Swift browser/bridge is superseded. V25 already has Rust CEF browser/helper lifecycle, state/store ownership, profile/private/auth flows and an owned-tab/read agent provider. Product application promotion, integrated profiles/agents, the full service/CLI and complete replacement remain open. No Swift build, maintained fallback or Swift test pass gates Rust work.

**Status:** Historical design and agent-contract reference. Extend the current `crab-agent`, `crab-protocol`, `crab-state`, `crab-cef` and Rune consumer; the active milestones and current evidence are in MASTER-PLAN.md.

**Supersession, 2026-11-14:** the earlier decision to keep the Swift browser as permanent owner, the proposed Swift `BrowserBridge`, AppKit-purge prerequisite, staffing lane, and T0/T1 sequence below are historical only. They are not implementation instructions. Do not create a new Swift-owned store, UI, or browser callback bridge. The old private bridge in §5 is a withdrawn intermediate architecture; its timeout, cancellation, error, and correlation requirements may inform Rust-owned boundaries, but it does not prescribe a Swift endpoint. Use [MASTER-PLAN.md](../MASTER-PLAN.md) for the active Rust-owned architecture and queue.

**Still useful:** source-derived agent-visible wire, tool, policy, grant, audit, discovery, transport, and safety contracts remain reference material, subject to verification against current source and the canonical plan. Historical line counts, staffing estimates, and task schedules are not current facts.

Use §4 and relevant appendices as agent compatibility references. Sections describing the old Swift-owned browser, private Swift bridge, extraction sequence, and rollout are historical. Validate retained contracts using existing fixtures, recorded behavior and Rust implementations. Historical Swift source can clarify semantics; executing or refreshing it is optional investigation, never a prerequisite. The active implementation plan is MASTER-PLAN.md.

---

## 0. Conventions

* File paths are repo-relative. Line numbers are as of 2026-11-09 and will drift — search by the symbol name if a line number moves.
* `§` references without a document prefix mean this document. `AGENT-SURFACE.md §N` and `ARCHITECTURE.md §N` mean the project documents.
* A task ID like `T1.4` is stable within this historical plan. Use current IDs from `MASTER-PLAN.md` for active work.
* The owner/size/dependency/acceptance convention describes only the historical task tables below; it does not supersede current assignment conventions.

---

## 1. Historical decision, goals, and non-goals

### 1.1 Historical intermediate decision (superseded)

The 2026-11-09 proposal was to re-implement the headless agent surface — `Sources/AgentSurface/` and the `crab` / `crab-mcp` clients — in Rust as a **separate process** (`crab-agentd`), while the Swift browser remained the sole browser and store owner and exposed a new private bridge. That retained-Swift-owner architecture is superseded by the user’s complete Swift-free Rust application direction. The **agent-facing wire remains a compatibility contract**: JSON-RPC semantics, tool catalogue, discovery files, audit format, and error shapes should not change without an explicit contract decision.

Why out-of-process and not an in-process Rust library linked via FFI:

1. **It matches the proven shape.** `Sources/CrabMCP/main.swift` already demonstrates that the MCP protocol is transport-independent (“lines go in, lines come out”, `MCPProtocol.swift:3-16`). An out-of-process server is one more transport of the same kind.
2. **It deletes the `@MainActor` sync-hop.** Today a tool call blocks to hop threads (`AgentSurfaceHost.call`, `AgentSurfaceHost.kt:1129`; the `readOnMainThread` refusal in `ToolCallError`). Over a socket, Swift answers asynchronously using the timeouts `EngineTab` already carries (`requestPageText(maxBytes:timeout:)`, `EngineTab.swift:125`). The whole deadlock class disappears by construction.
3. **It keeps failure domains honest.** A crashing agent server degrades to “no agent surface” while the browser keeps browsing. This is the user-visible form of `AGENT-SURFACE.md` §9 (“the surface can be removed”) — killing a process, not gutting a target.
4. **Cost accepted:** one more process to supervise (spawn, discovery, `protocol_version` check, stale-socket handling). Every one of those mechanisms already exists in `CrabMCP/main.swift` / `AgentSurfaceDiscovery.swift` and is reused, not invented.

The rejected alternatives, for the record:

| Alternative | Why rejected |
|---|---|
| In-process Rust staticlib via FFI | `EngineBridge` contracts (`EngineTab`, `EngineApplication`) would have to cross an FFI boundary on `@MainActor` state; Rust `Send`/`Sync` vs Swift actors becomes a permanent negotiation instead of a socket. |
| Full browser rewrite in Rust (CEF via `cef-rs` + Rust GUI) | In the original 2026-11-09 decision this was deferred as a large follow-on. That deferral is superseded: the Swift-free Rust application is now the required end state in [MASTER-PLAN.md](../MASTER-PLAN.md). |
| C++ backend instead of Rust | Loses the safety story that makes an async, multi-client, socket-serving process boring. No engineering advantage here; `cef-rs` also gives the future CEF layer a home. |

### 1.2 Historical goals (reference only)

| # | Goal | Measurable criterion |
|---|---|---|
| G1 | Agent surface runs without the Swift app’s in-process host | `crab-agentd` serves `tools/list` + `tools/call` with `CRAB_AGENT_BACKEND=rust`; `AgentSurfaceHost.start()` is a no-op in that mode |
| G2 | No agent-visible change | Golden fixtures (§7.2) identical under `swift` and `rust` backends; `scripts/local-smoke.sh` green on both |
| G3 | Safety boundary preserved and proven | `PolicyEngine`, audit digests, token handling, loopback-only + no-CORS + no-chunked-body invariants verified live (§9.2); threat-model gate names the new processes (§9.3) |
| G4 | Swift browser keeps working unchanged | Historical intermediate-migration goal only; not the final architecture or an active implementation gate. |
| G5 | Headless core is portable | `cargo test` + `cargo build` green on macOS (this machine); CI lane added (§9.1). Windows/Linux are explicitly *not* claimed by this slice |
| G6 | Swift `AgentSurface` is deleted, not left dormant | After cutover, `Sources/AgentSurface/` and the Swift `AgentSurface` target are removed; `scripts/check-engine-seam.sh` is updated to enforce the new leaf rule (§7.1) |

### 1.3 Historical non-goals (superseded where they conflict)

* CEF rewrite or `cef-rs` integration.
* GUI changes (`Features/`, `UI/`, `TerminalKit/`, SwiftUI/AppKit chrome).

These were exclusions from the earlier agent-only slice; they are now required parts of the Rust replacement program in [MASTER-PLAN.md](../MASTER-PLAN.md).
* A second engine, offscreen rendering, or any renderer-swap work.
* macOS → Windows/Linux deployment of the Rust server. The crate is written portably (no `Darwin`-only logic in `crab-protocol`/`crab-state`), but only macOS `AF_UNIX` is wired in this slice (see `D2`, §11.2).
* Any change to the tool catalogue, capability vocabulary, or ID vocabulary. Adding a tool after this slice is a separate, normal change — it must map through `PolicyEngine` like every tool today (`PolicyEngineTests` enforces coverage).

---

## 2. Historical source inventory (measured 2026-11-09)

### 2.1 Then-current Swift dependency graph (enforced at the time by `Package.swift` + `scripts/check-engine-seam.sh`)

```
EngineBridge  ← the seam. No CEF, no product logic.        (Foundation + AppKit-in-2-files)
BaseKit       ← domain models, utilities, agent seams       (Foundation + EngineBridge)
UI            ← design system + AppKit bridges              (EngineBridge + BaseKit)
Features      ← product surfaces                            (EngineBridge + BaseKit + UI + TerminalKit)
AgentSurface  ← MCP tools, policy, audit. Leaf: nothing     (EngineBridge + BaseKit)
                depends on it except the executables.
CefEngine     ← the ONLY module that may import CefSwift/CefKit
CrabApp       ← composition root; the ONE place that picks a backend (all of the above)
CrabMCP / CrabCLI ← thin socket clients of the same surface (AgentSurface + BaseKit + EngineBridge)
```

`Package.swift:40-98` declares this graph; `scripts/check-engine-seam.sh` fails the build if a target outside `CefEngine/`/`CrabApp/` imports CEF. The `AgentSurface` leaf property is currently a convention (documented in `AGENT-SURFACE.md` §9 and in `BaseKit/AgentSurfaceControlling.swift`’s doc comment) — Phase 0 turns it into a checked rule (§7.1).

Import analysis across the headless modules (2026-11-09):

| Module | Files | Lines | Imports beyond `Foundation` |
|---|---|---|---|
| `AgentSurface` | 32 | 18,234 | `BaseKit` (10 files), `EngineBridge` (8), `Darwin` (7), `CryptoKit` (3), `Security` (1), `UniformTypeIdentifiers` (1) |
| `BaseKit` | 54 | 13,617 | `EngineBridge` (20), `Security` (2), `TCPProbe`, `SQLite3`, `os`, `CryptoKit` (1 each) |
| `EngineBridge` | 20 | 3,927 | `AppKit` in **2 files only** (`EngineTab.swift`, `EngineApplication.swift`) |
| `CrabCLI` + `CrabCLIKit` + `CrabMCP` | 11 | 1,812 | `AgentSurface`, `BaseKit`, `EngineBridge`, `Darwin`, `Foundation` |

`Features/` (56 files, 18,705 lines; SwiftUI/AppKit) and `UI/` (14 files, 1,752) are not part of this slice. `CefEngine/` (25 files, 5,175 + 2,827-line `CefInjectedScripts.swift`) is not part of this slice.

### 2.2 The host being replaced

`AgentSurfaceHost` (`AgentSurface/AgentSurfaceHost.swift`, 5,997 lines) is the composition root of the surface. It owns:

* Transports: `UnixSocketChannel` (399 lines, `AF_UNIX`, `0600`), `LoopbackHTTPServer` (756) + `HTTPEventStream` (198, SSE for `GET /mcp`).
* Protocol: `MCPProtocol` (324) + `MCPServer` (367) + `MCPProtocolRevision` (floor negotiation) + `MCPToolWire` (100, `structuredContent` + prose pairing).
* Safety: `PolicyEngine` (427) + `AuditLog` (505) + `SessionGrant` (209) + `AgentSessions` (159).
* Discovery/status: `AgentSurfaceDiscovery` (198), `AgentStatus` (693 — the `agent-status.json` sidecar), `AgentDoctor` (541), `LoopbackProbe` (98), `AgentToken` (220).
* Dispatch: `ToolCatalog` (2,827 — descriptors + validators) + `BrowserSnapshot` (2,010 — pure model→payload projection) + the `dispatch` switch in `AgentSurfaceHost` (one `case "<tool>"` per tool, §Appendix A).

Live entry points — a Rust port must reproduce all of them:

| Entry | What it does | Swift source |
|---|---|---|
| stdio MCP (`crab-mcp` proxy) | Agent spawns binary, speaks MCP on stdin/stdout | `Sources/CrabMCP/main.swift` (117 lines) |
| Tier-1 socket | `AF_UNIX` `0600` socket under support dir; the socket *is* the credential | `UnixSocketChannel.swift` + `AgentSurfaceHost.accept` (`AgentSurfaceHost.swift:843`) |
| Tier-2 HTTP | `127.0.0.1` only, Bearer token (in-memory only), `POST /mcp`, `GET /mcp` SSE, `DELETE /mcp`, `GET /healthz` | `LoopbackHTTPServer.swift:614` route table; `HTTPRequestValidator.swift`; `AgentToken.swift` |
| Read-only observer socket | Second `0600` socket, sessions fixed to `SessionGrant.observer` at accept | `AgentSurfaceHost.swift:843`, `SessionGrant.observer` (`SessionGrant.swift:101`) |
| Discovery files | `agent-surface.json` (map) + `agent-status.json` (sidecar), both `0600`, atomic writes | `AgentSurfaceDiscovery.swift`, `AgentStatus.swift:441` |
| `crab exec|repl|status|doctor` | CLI client of the same socket | `Sources/CrabCLI/main.swift` (686) + `CrabCLIKit/` |
| `crab mcp` / `crab tools` | Config snippet + catalogue listing | `CrabCLIKit/MCPSnippet.swift`, `CrabCLI/main.swift:505-539` |

State in (what the host reads/acts on — becomes the bridge):

```swift
// CrabMain.swift:371-423 (wired in CrabMain.swift, consumed by AgentSurfaceHost.init)
stateProvider:       () -> AgentSurfaceState  // workspace + history + downloads + activeWindowID
actionPerformer:     AgentActionPerforming    // tab verbs (WindowRegistry routes item → controller)
pageReader:          AgentPageReading         // get_page_text, distilled DOM, handles, tables…
pageActor:           AgentPageActing          // click, type_text, fill, press_key, scroll…
navigationObserver:  AgentNavigationObserving  // wait_for_navigation / wait_for_load_state
tabObserver:         AgentTabObservation      // live-engine half of get_tab (loading, zoom, mute…)
activityReporter:    (weak) BrowserController  // person sees what the agent did (never a cycle)
agentSurfaceControlling: BaseKit protocol      // chrome ↔ host control without naming the host type
```

Events out (what the browser pushes — becomes bridge events): `AgentEvents.swift` (295 lines) — `tab_created`, `tab_closed`, `navigation_started`, `navigation_finished`, `load_failed`, `title_changed`, `download_started`, `space_changed`, `agent_action_completed` (Appendix B). Delivered only to sessions on the same profile (`shouldPublish`, `AgentSurfaceHost.swift:1717`).

### 2.3 The seam leaks (the only two files that block Rust)

`EngineBridge` was built to keep the *engine* swappable, not to be platform-agnostic — its own comment says so (`EngineTab.swift:7`):

* `EngineTab.view: NSView` (`EngineTab.swift:21`) — used by `UI/EngineWebView.swift` (adopt-don’t-re-parent, `EngineWebView.swift:76-89`), `Features/BrowserController.swift` (3 sites: `makeTab(for:in:bounds:)`, two `retirementHost.addSubview(tab.view)` moves, `window ===` identity checks), `CefEngine/CefEngineTab.swift:44`.
* `EngineApplication.makeTab(in container: NSView, bounds: CGRect)` (`EngineApplication.swift:135-136`) — used by `CefEngine/CefEngineApplication.swift:49`, `BrowserController.swift:1229`.

Everything else in the headless stack is already `Foundation`-only. `BaseKit/PaneLayoutGeometry.swift` uses `CGRect` for pane frames (pure geometry, no AppKit semantics) — port as a `Rect { x, y, width, height: f64 }` and keep the arithmetic identical (there are geometry tests).

### 2.4 Platform shims to replace (complete list)

| Today | Where | Rust replacement | Notes |
|---|---|---|---|
| `CryptoKit` SHA-256 | `AuditLog.swift`, `AgentToken.swift`, `BaseKit/SecretStore.swift` | `sha2` | Digests must be byte-identical (domain strings in §Appendix D). Test against known vectors. |
| `Darwin` sockets | `UnixSocketChannel.swift`, `LoopbackProbe.swift`, `LoopbackHTTPServer.swift` | `tokio::net::{UnixListener, UnixStream, TcpListener}` + `libc` for probe | Probe semantics are non-negotiable (see §6.3): brackets carry `rawValue` vs `connectHost`; writable ≠ connected (`SO_ERROR` poll); `cdpPort: 0` when nothing answers. |
| `Security` (Keychain) | `BaseKit/SecretStore.swift`, `AgentToken.swift` | `keyring` | Secret values never on the wire, never in discovery. Same rule as today. |
| `SQLite3` | `BaseKit/BrowserImport.swift` (Chrome-family bookmarks/history import) | `rusqlite` | Swift keeps this (it reads the local filesystem, not the engine). Rust does **not** need it in this slice — listed only so nobody “helpfully” ports it. |
| `TCPProbe` C shim | `Sources/TCPProbe/` (C) | `tcp2` / per-OS `/proc/net/tcp` | CDP-attachment detection; `unavailable` is an honest answer, a false zero is not (`CDPAttachment.swift`). |
| `os` / `os_log` | `BaseKit/AppLog.swift` | `tracing` | Same “no page text/URLs” rule; `scripts/check-log-hygiene.sh` re-run against Rust output. |
| `UniformTypeIdentifiers` | `AgentUploadInbox.swift`, `WorkPage.swift` | `mime` / `infer` | Upload inbox: agent names a file, never a path; only `<support>/agent-uploads/`; Swift owns the inbox dir + grant. |
| `DispatchQueue` / Swift concurrency | Everywhere | `tokio` (`Arc`/`Mutex` where Swift uses `NSLock`; `AgentSessionRegistry`’s lock maps to `tokio::sync::Mutex` or `RwLock`) | No `@MainActor` in Rust. All shared state behind explicit locks; session registry is the one with concurrent readers (§6.2). |

### 2.5 Test surface

| Suite | Files | What maps to Rust |
|---|---|---|
| `Tests/AgentSurfaceTests/` (21 files) | `PolicyEngineTests`, `ToolCatalogTests`, `AuditLogTests`, `SessionGrantTests`, `MCPProtocolTests`, `AgentSurfaceDiscoveryTests`, `AgentStatusTests`, `AgentJournalTests`, `AgentHTTPBoundaryTests`, `AgentSurfaceAdversarialTests`, `AgentScopeWiringTests`, `AgentVerbSurfaceTests`, `AgentEventTests`, `AgentConversationTests`, `AgentUploadInboxTests`, `PageContextAuditTests`, `PageSessionTransportTests`, `MCPProtocolNegotiationTests` | **Must be mirrored.** These are the safety net; §9.1 defines the equivalence rule. |
| `Tests/BaseKitTests/` (relevant subset) | `AgentPageActingTests`, `PageSessionTests`, workspace/undo/sidebar tests | Model + ID tests mirrored; pane-layout geometry tests mirrored as `crab-state`. |
| `Tests/CrabCLIKitTests/` | `MCPSnippetTests`, CLI arg tests | Mirrored for the Rust `crab` binary. |
| `Tests/FeaturesTests/` (37 files) | `Agent*Tests` (scope, reclaim, field, frame, screenshot, scroll…) | Historical interim plan: keep testing the Swift provider endpoint. Superseded; replacement browser/agent behaviors and their tests belong to the Rust application per [MASTER-PLAN.md](../MASTER-PLAN.md). |

---

## 3. Historical intermediate architecture (not the target)

```
Agent (Claude Desktop / Cursor / Codex / `crab exec`)
   │
   ├─ stdio ─────────────► crab-mcp (proxy, Rust) ──Unix socket 0600──┐
   │                                                                 ▼
   ├─ Unix socket (tier 1) ────────────────────────────────────► crab-agentd (Rust)
   ├─ HTTP 127.0.0.1 (tier 2) + Bearer ────────────────────────►   │  MCP + policy + audit
   └─ read-only Unix socket ───────────────────────────────────►   │  discovery/status
                                                                   └───────┬───────────────┘
                                                              PRIVATE bridge:
                                                              browser-bridge.sock (0600)
                                                              versioned JSON, NOT agent-facing
                                                ┌──────────────────────────▼───────────┐
                                                │  CrabScape.app (Swift, unchanged)  │
                                                │  BrowserBridge (Swift, new, tiny)  │
                                                │  BrowserController + WindowRegistry│
                                                │  CefEngine (unchanged)             │
                                                └────────────────────────────────────┘
```

* **Rust (`crab-agentd`) is the only thing an agent can talk to.** It owns the MCP server, tool catalogue, policy decisions, audit log, discovery/status files, tier-2 HTTP + event stream, stdio sessions, and `crab doctor/status/repl/exec` client logic.
* **Swift (`CrabScape.app`) is the only thing that can touch the browser.** It owns workspace persistence, history/downloads, tabs, CEF, page reads/actions, navigation waits, cooperation/person turns. It exposes them over the private bridge. The six `CrabMain.swift` seams become bridge RPC methods verbatim (§5).
* **Process supervision:** `CrabApp` spawns `crab-agentd` (same pattern as today’s sibling-binary `crab`/`crab-mcp` in `scripts/bundle.sh`), passes the support dir + `protocol_version`, and waits for `agent-surface.json` to appear before the browser is considered agent-ready. If the Rust process dies, the browser keeps browsing and the discovery file is removed/updated to “no agent surface” — the same honesty rule as a stale socket today (`CrabMCP/main.swift` pid check). See decision `D1` (§11.2).

### 3.1 Process & file ownership after cutover

| File / state | Writer | Reader | Rule |
|---|---|---|---|
| `workspace.json`, `settings.json`, `page-sessions.json`, history/downloads stores | Swift (unchanged) | Swift; Rust reads snapshots via bridge only | Rust never writes Swift’s persistence. |
| `audit.jsonl` (digest-only) | Rust | Person / tooling | Page text/URLs absent; see Appendix D. |
| `agent-surface.json`, `agent-status.json` (`0600`, atomic) | Rust | `crab-mcp`, `crab doctor/status`, agents | **Never carries the bearer token** (§4.2). |
| `DevToolsActivePort` (CEF’s file) | CEF (unchanged) | Rust (reads + copies into discovery, same as today) | Rust copies the value; it does not invent a format. |
| Profile storage, cookies, keychain secrets | CEF / OS keychain via Swift | nobody directly | Rust reaches page content only via bridge reads. |
| Bearer token (tier 2) | Rust mints in-memory | Person, via Settings reveal (once) | Never persisted, never in discovery/status/audit (§4.2). |

### 3.2 Failure & lifecycle rules

* **Bridge disconnect mid-call:** the in-flight tool call returns a *tool failure* (`isError: true`, §4.1), never a hang. Swift-side page reads already have timeouts; the bridge preserves them (§5.4). A timed-out act is reported as “outcome unknown — inspect the page before retrying” (the wording of `CrabCLI`’s timeout error, `CrabCLI/main.swift:74`), because the input may have reached the engine.
* **Rust process death:** Swift detects the closed bridge, removes/updates `agent-surface.json`, and the Agent panel shows “Agent surface unavailable” (a state, not a crash). Relaunch respawns `crab-agentd`.
* **Stale files:** a discovery file whose `pid` is dead is treated as “no browser” by every client (today’s `CrabMCP/main.swift` rule). Rust `crab-mcp` and `crab` preserve it verbatim.
* **No silent fallback:** if the bridge `protocol_version` mismatches, the Rust server refuses to serve and says which versions it speaks. A half-decoded tool call is worse than a hard refusal.

---

## 4. Contracts that must not change (agent-visible)

These are frozen by this plan. A Rust implementation that changes any of them is a bug, not a refactoring. Golden fixtures (§9.1) pin each one.

### 4.1 JSON-RPC / MCP wire

* **Transport:** newline-delimited JSON, one message per line, no trailing newline in the channel abstraction (`MCPProtocol.swift:14-16`). Transports own framing.
* **Methods:** `initialize`, `ping`, `notifications/initialized`, `tools/list`, `tools/call`. Anything else → `-32601` (`methodNotFound`). `MCPServer.swift:154-182`.
* **Two kinds of failure, never confused** (`MCPServer.swift:10-24`):
  * Protocol failure (not JSON, no method, `tools/call` without a name) → JSON-RPC `error` object (`-32700`, `-32601`, `-32602`, `-32603` only — Appendix C).
  * Tool failure (no such tab, out-of-range argument) → **successful** response with `result.isError: true`. A client must be able to tell “the browser says there is no such tab” from “the server is broken”; the correct responses are opposite (read the message vs reconnect).
* **Silence rule:** a non-object line, a blank line, and a batch array are answered with **silence**, not `-32600` (a non-object cannot carry an `id`; a reply would echo `null` and land in the client’s stream as an answer to nothing). `MCPProtocol.swift:61-77`.
* **IDs:** string, number, and explicit `null` preserved exactly; never funnelled through `Double` (`MCPProtocol.swift:81-100`). Porting trap: Rust must not normalise `1` → `1.0`.
* **`tools/call` shape:** `params.name` is a string; `params.arguments` is an object reduced to `[String: String]` before the handler sees it (`MCPServer.swift:50-57`). A tool that must parse JSON is a tool that can be handed `{"tab_id": {"$ne": null}}`. This reduction is why `ToolCatalog.validate*` takes strings.
* **Revision floor:** `MCPProtocolRevision.floor` + capability advertisement only for what is implemented (`MCPServer.swift:59-67`). Never advertise a feature because a revision implies it.

### 4.2 Discovery files and secrets

`agent-surface.json` (`AgentSurfaceDiscovery.swift:27-198`): `cdpAddress` (URL form, `[::1]` brackets *included*), `cdpPort`, `mcpSocketPath`, `readOnlySocketPath`, `agentHTTPAddress` (`127.0.0.1` or `""`), `agentHTTPPort` (0 = off), `agentHTTPListening`, `pid` (Int32), `startedAt` (ISO-8601). The hand-written decoder defaults every `agentHTTP*`/`readOnlySocketPath` key — an old file reads as “no HTTP endpoint”, never as “no browser”. **The bearer token is absent from this file by design** (`AgentSurfaceDiscovery.swift:24-26`).

`agent-status.json` (`AgentStatus.swift`, 693 lines): host pid/start, listener socket/mode/inode, stdio holder (kernel-reported peer pid/executable/start, connect time, last request, capabilities, read-only), HTTP sessions, CDP state. `0600`, atomic. `crab doctor` reads it *without connecting* and returns exit `0` (healthy), `1` (no browser), `2` (holder named), `3` (status unavailable).

`DevToolsActivePort` (written by CEF, read by the server): line 1 port, line 2 WebSocket path. Split on *any* newline (CRLF-safe), validate `1…65535` (`AgentSurfaceDiscovery.swift:167-175`).

### 4.3 Capability vocabulary (wire names — renaming is a contract change)

```
read:sidebar · read:page · act:tabs(own) · act:page · ask:user
act:profile · navigate:file · execute:javascript · use:secret · upload:file
```

(`SessionGrant.swift:14-64`.) Every tool maps to exactly one (`PolicyEngine.toolCapabilities`, `PolicyEngine.swift:265-426`); the full 68-tool table is Appendix A. Notes an implementer must internalise:

* `run` maps to `read:sidebar` *deliberately* — each step is judged separately, so the envelope can never escalate. An implementer who “fixes” this to a union reintroduces elevation.
* `navigate`’s required capability depends on the *destination scheme*, not the tool name: `file:` (any URL-carrying tool, case-insensitive) → `navigate:file` (`PolicyEngine.swift:247-263`). The original hole this closed was `open_tab` to `file:///etc/hosts` being allowed while `navigate` to `file:` was denied.
* `act:profile` and `execute:javascript` are refusal labels (`isRequestable == false`). Holding them changes nothing; an approval for one would be theatre.
* `isReadOnly` = “holds none of `mutating`”. `ask:user` is mutating (an approval widens a later grant) even though asking alone changes nothing.

### 4.4 ID vocabulary (addressing scheme, `Identifiers.swift` + `EngineIdentity.swift`)

`ws_*` window · `sp_*` space · `fd_*` folder · `si_*` sidebar item (tab entry, distinct from `EngineTabID`) · `pn_*` pane · `ps_*` page session (durable chat, distinct from `as_*` transport session) · `as_*` agent session · `pt_*` person turn · `tb_*` engine tab (on the wire). Minted once, never positional, `lowercased()` UUID suffix. An agent must never say “the third tab”.

### 4.5 Audit record (digest-only)

`AuditEntry` fields, digest spec (`"crab-audit-v1\0" + tool + "\0" + sorted "k=v" joined "\0"`, hex SHA-256), `targetSelector` cap/sanitise (256 chars, control chars → space, collapse runs), `valueDigest` (`"crab-audit-value-v1\0" + value`), millisecond-normalised timestamps, `Outcome ∈ {allowed, denied, failed}`, `Initiator ∈ {agent, person}`, CaMeL-lite `derivedFromPage`, `callID`, `targetIDs` (app IDs verbatim, unknown supplied IDs field-separated-digested). Full spec: Appendix D. The invariant `scripts/release-boundary-smoke.sh` proves live: **no page text, no URLs, no bearer token in audit/discovery/status**.

---

## 5. Historical Swift-bridge proposal (withdrawn)

The following socket contract was designed for a Swift browser provider. No Swift provider or callback bridge is part of the active architecture. Retain useful behavior requirements—versioned messages, bounded payloads, honest timeouts, cancellation, and unknown outcome after a timed-out act—when designing Rust-owned process/module boundaries. Concrete transports and schemas must follow [MASTER-PLAN.md](../MASTER-PLAN.md), not this retired endpoint design.

### 5.1 Transport

* `browser-bridge.sock` — `AF_UNIX`, `0600`, in the support directory next to `agent.sock` (or at `CRAB_SUPPORT_DIR` when set, resolved through the same `SupportDirectory.resolved` the discovery file uses, so scratch launches agree).
* One Swift listener, one Rust client. Rust connects on startup, reconnects with backoff on drop. Swift accepts exactly one connection at a time and replaces it on reconnect (the old connection is reset, never multiplexed).
* Framing: newline-delimited JSON, same rule as MCP (`send` adds the newline; `onLine` carries no trailing newline). Version negotiated first: first message both ways carries `protocol_version` (integer, start at `1`) + support dir; mismatch → both sides close with a logged reason, Rust refuses to serve.
* **Never bound to TCP.** The bridge has no port, no URL, no client that isn’t `crab-agentd`. The threat model names it explicitly (§9.3).

### 5.2 Methods (request → response, all async with `timeout_ms`)

| Bridge method | Swift implementation today | Returns (provenance in brackets) |
|---|---|---|
| `state_snapshot` | `CrabMain.stateProvider` → `AgentSurfaceState` + `BrowserSnapshot` projections | workspace/history/downloads payloads [appState, except title-bearing views: `pageContent`] |
| `tab_action` (open/navigate/close/pin/move/reload/stop/back/forward/zoom/pane-width/restore) | `actionPerformer` (`WindowRegistry` route) | Actions until a timeout; `changed` is honest about what was observed |
| `page_read` (text/distilled/outline/handles/table/grep/console/dialog/surfaces/field/frames/point/selector-wait/quiet-wait/rows-wait) | `pageReader` (`WindowRegistry`) | The `AgentPage*` structs → payloads [pageContent] |
| `page_act` (click/type/fill/check/set_field/commit/upload/press_key/scroll/scroll_into_view/click_at/select_option/handle_dialog/cancel_surface) | `pageActor` (`WindowRegistry`) | `AgentPageClick`/`AgentPageTyping`… → `ToolCallOutcome + PageChange` (DEC-9/DEC-B13) |
| `wait_navigation` (load state, load finished, quiet) | `navigationObserver` | Evidence, not a boolean: url/title/`is_loading`/`timed_out`/timestamp (`wait_for_navigation` contract) |
| `tab_observe` | `tabObserver` | Live-engine `get_tab` half (loading, history availability, zoom, mute) |
| `cooperation` (shared goals, handback, page sessions, person turns, `submit_work`/`list_work`) | `BrowserController: AgentCooperationAuthorizing`, `AgentWorkManaging`, `AgentPageSessionRouting` | Page-session + work-review payloads; private/pr unresolved pages never read |
| `event_subscribe` / `event` (push) | `registry.attachAgentEventReporter` | `AgentEvent` vocabulary, profile-scoped (§2.2) |
| `activity` (push) | `host.activityReporter` (weak `BrowserController`) | What the agent did / asked, for the person’s activity model |

Every bridge response carries `call_id` (the Rust-minted correlation ID, matching today’s `ToolResult.callID` / audit join) and, where the operation already has one, `documentVersion` + URL (`PageContextIdentity`) so a read-then-act race is detectable.

### 5.3 Bridge errors

A bridge error becomes a **tool failure** (`isError: true` with a `ToolFailure` machine-readable code: `no_such_handle`, `timed_out`, `foreign_item`, `no_page_session`, … — the `ToolFailure`/`ToolLoss` shapes in `AgentSurfaceHost.swift:96-186`). Never a JSON-RPC error. `reply_too_large` is the same rule one layer up (`MCPToolWire.maximumMessageBytes`).

### 5.4 Timeouts & cancellation

* Each bridge method has a `timeout_ms` from the Rust side (defaults per family: reads ~ seconds, page reads inherit `EngineTab`’s `Duration`, waits inherit their own budgets). Swift honours it and returns `timed_out` with what *is* known (the `wait_for_navigation` evidence shape), never a bare boolean.
* Client disconnect cancels the pending bridge call. Swift must not fire the input after the agent has gone away — clicks delivered to a dead session’s tab are how a wedged host becomes a security incident. (Today this is `AgentSurfaceHost.clientDisconnected` + `ToolCallError.sessionEnded`; preserve the meaning.)
* A page read issued from the wrong thread is refused, not deadlocked (today’s `readOnMainThread`). In the bridge this is “Swift is busy; call timed out”, with the same honest uncertainty.

---

## 6. Historical agent-service Rust workspace proposal and porting notes

The crate graph and dependency exclusions below describe the former headless-only design. They do not constrain the current Rust application workspace, which includes native CEF and UI/state crates. The agent module boundaries, concurrency concerns, and compatibility traps remain useful reference material where they fit the active architecture.

```
rust/
├── Cargo.toml                  # workspace; MSRV + edition pinned; cargo test lane in CI
├── crab-protocol/              # pure serde: ToolResult/ToolDescriptor, SessionGrant/Capability,
│   │                           # MCP wire (MCPID/MCPValue/MCPError), discovery/status, AuditEntry,
│   │                           # MCPToolWire, PageChange/ToolCallOutcome, InjectionSignal
│   ├── src/{lib,tool_result,descriptor,grant,mcp_wire,discovery,status,audit,tool_wire}.rs
│   └── tests/fixtures/         # golden JSON (§9.1) — shared with Swift tests
├── crab-state/                 # pure models: Identifiers, Workspace/Space/SidebarItem/Profile,
│   │                           # History/Downloads/Settings, PaneLayout(+geometry), Undo edits
│   └── src/{lib,ids,workspace,space,sidebar_item,profile,history,downloads,settings,pane_layout}.rs
├── crab-agent/                 # the server: MCPServer+dispatch, PolicyEngine, AgentSessions,
│   │                           # AuditLog, UnixSocketChannel, LoopbackHTTPServer+SSE,
│   │                           # LoopbackProbe, AgentDoctor/Status, AgentToken, PageValueExtractor
│   └── src/{lib,mcp_server,policy,sessions,audit,unix_socket,http_server,event_stream,
│             probe,doctor,status,token,page_values,tool_catalog}.rs (+ tool_catalog/ by family)
├── crab-bridge/                # client: connect/version-check, state_snapshot/page_read/page_act/
│   │                           # wait/event/cooperation, timeouts, reconnect
│   └── src/{lib,client,protocol}.rs
├── crab-agentd/ (bin)          # entry: args (support dir, backend flag, version), bind, discover, supervise
└── crab-mcp/ (bin) / crab/ (bin)
```

Crate dependency rule (mirrors the Swift leaf rule): `crab-protocol` depends on nothing but `serde`; `crab-state` on `crab-protocol`; `crab-agent` on `crab-protocol` + `crab-state` + `crab-bridge`; `crab-bridge` on `crab-protocol` only; binaries depend on `crab-agent`. **No crate depends on CEF, AppKit, or any GUI type.** Cargo feature flags are not needed; platform differences are `#[cfg]` shims inside `crab-agent` (probe, sockets).

External crates (all standard; no Chester Hill Solutions Rust packages cover this surface, so nothing to reuse there):

| Crate | For | Version policy |
|---|---|---|
| `serde`, `serde_json` | All wire + persistence formats | Pinned; `Cargo.lock` committed |
| `tokio` (full) | Async runtime, `UnixListener`, TCP, timers, SSE | Pinned |
| `sha2` | Audit/correlation digests | Pinned |
| `uuid` | ID minting (mirror `lowercased()` form) | Pinned |
| `thiserror` | Error types (bridge, protocol) | Pinned |
| `tracing` + `tracing-subscriber` | Logging (`os_log` replacement) | Pinned; JSON to file per hygiene gate |
| `keyring` | Keychain secrets | macOS only in this slice |
| `mime` / `infer` | Upload inbox types | Pinned |
| `libc` | `SO_ERROR` probe, peer identity | Pinned |

`rusqlite` and `tcp2` are **not** needed in this slice (Swift keeps import + TCP-table detection; see §2.4) and are not added.

### 6.1 `AgentSurfaceHost.swift` (5,997 lines) — how it splits

The file is the argument for splitting first, not last. Target Rust modules:

| Rust module | Swift origin | Size note |
|---|---|---|
| `mcp_server` | `MCPProtocol.swift` + `MCPServer.swift` (691 combined) | Pure; no state beyond the channel. Port first. |
| `tool_catalog` (split: `tab`, `page_read`, `page_act`, `nav`, `person`, `work`, `run`) | `ToolCatalog.swift` (2,827) | Descriptors + `validate*` arg parsers (5,780-line validation surface). Split by family so each lands reviewably. |
| `policy` | `PolicyEngine.swift` (427) | Pure; no I/O, no clock. The §4.3 table is the spec. |
| `sessions` | `AgentSessions.swift` (159) + `SessionGrant.swift` (209) | `NSLock` → `tokio::sync::Mutex`/`RwLock`. `as_` IDs via `uuid` + `AgentToken` seeding. |
| `audit` | `AuditLog.swift` (505) + `AgentJournal.swift` (553) | Append-only JSONL; digests byte-identical (§4.5). |
| `unix_socket` | `UnixSocketChannel.swift` (399) | Framing rule preserved (§4.1). |
| `http_server` + `event_stream` | `LoopbackHTTPServer.swift` (756) + `HTTPEventStream.swift` (198) + `HTTPRequestParser/Validator.swift` (712) | Hand-rolled HTTP stays hand-rolled (no framework migration): the four non-negotiables (loopback-only, token, no CORS, no chunked) are proven by raw requests (`release-boundary-smoke.sh`). |
| `discovery` / `status` / `doctor` | `AgentSurfaceDiscovery.swift`, `AgentStatus.swift`, `AgentDoctor.swift`, `LoopbackProbe.swift` | `0600` + atomic + `pid`-staleness. |
| `dispatch` (`tool_catalog` call sites) | `AgentSurfaceHost.dispatch` (`AgentSurfaceHost.swift:1806+`) + `perform`/`authorizeRunSteps`/`operationContext` | **The only module that talks to the bridge.** One `async fn` per tool family calling `crab-bridge`. |
| `browser_snapshot` | `BrowserSnapshot.swift` (2,010) | Pure projection; port as-is after `crab-state`. Provenance comments are spec — carry them over as doc comments. |

### 6.2 Concurrency in Rust (no `@MainActor`)

* Session registry: one `Arc<Mutex<Registry>>`; approvals/page-values alongside records (separate lifetimes, as today — an approval must survive a pre-`initialize` call but never a `close`).
* Per-connection `MCPServer` instance: one task per connection, `oneshot` channels for request/response (the bridge owns the ordering; do not serialise connections inside the server — session limits are a transport decision, §4.1).
* Audit: single-writer task with a bounded `mpsc` channel; back-pressure is a dropped/audited event, never a blocked tool call.
* Events: `broadcast` channel filtered by profile at publish (today’s `shouldPublish` rule), SSE fan-out per connection with bounded back-pressure (`HTTPEventStream` semantics).

### 6.3 Non-negotiable porting traps (each has a test that fails if missed)

1. **Check the file, not the port.** The original bug published `[::1]` while CEF listened on IPv4. `LoopbackProbe` measures which family answers (URL form vs bracket-free `connectHost`, `poll` + `SO_ERROR` check, `cdpPort: 0` when nothing answers). Port the probe **before** the discovery writer.
2. **`call_id` / `injection_signal` snake_case** in `ToolResult.CodingKeys` — the first field where Swift and wire spelling disagree. Synthesised serde will ship the wrong key.
3. **Numeric JSON-RPC IDs preserved exactly** (`MCPID`). Rust `serde_json::Value` handles this if you keep `Number` as-is — do not round-trip through `f64`.
4. **Silence on blank/non-object/batch** (§4.1). A Rust `serde_json` “helpfully” answering `-32600` breaks every client that sends a stray newline.
5. **stdout unbuffered in `crab-mcp`** (`FileHandle`, not `print`). A buffered stdout pipe hangs an agent waiting for a reply (`CrabMCP/main.swift:73-78`).
6. **`isError: true` on tool failures**, never a JSON-RPC error (§4.1).
7. **Bearer token never in discovery/status/audit** (§4.2) — `release-boundary-smoke.sh` proves it live; keep it green.
8. **`run`’s weak `read:sidebar` mapping** (§4.3) — an implementer “improving” this reintroduces escalation.
9. **`file:` scheme check is destination-based and case-insensitive** (§4.3), applied to every URL-carrying tool.
10. **Audit digests domain-separated + key-sorted** (Appendix D). A naive “hash the args JSON” breaks forensic joins.

---

## 7. Historical Swift-side implementation proposal (withdrawn)

This section is preserved to explain the original extraction sequence only. Do not create the proposed Swift bridge, perform the AppKit seam purge as a prerequisite, or use its acceptance criteria as active Rust gates. The complete Swift-free replacement and current acceptance criteria live in [MASTER-PLAN.md](../MASTER-PLAN.md).

### 7.1 Phase 0: the two-file AppKit purge (behaviour-preserving)

Replace `NSView` with an opaque handle across the seam; no caller changes semantics.

```swift
// EngineBridge (new)
public struct EngineViewHandle: Sendable, Hashable { public let rawValue: String /* or UUID */ }
public struct EngineBounds: Sendable, Equatable { public var x, y, width, height: Double }
```

| File | Change |
|---|---|
| `EngineBridge/EngineTab.swift` | `var view: NSView` → `var viewHandle: EngineViewHandle`; `import AppKit` → removed. |
| `EngineBridge/EngineApplication.swift` | `makeTab(in container: NSView, bounds: CGRect)` → `makeTab(in container: EngineViewHandle, bounds: EngineBounds)`; `import AppKit` → removed. |
| `CefEngine/CefEngineTab.swift`, `CefEngineApplication.swift` | Tag the existing `NSView` on construction (`EngineViewHandle(rawValue: ObjectIdentifier(container))` or a token the CEF layer owns); no re-parenting change. |
| `UI/EngineWebView.swift` | `created.view` → `created.viewHandle` → look up the tagged `NSView` at the same two sites (adopt/don’t-re-parent + `layout()`). |
| `Features/BrowserController.swift` | The 3 handle sites (§2.3) become handle-identity checks; `tab.view.window` → host-view lookup. |
| `scripts/check-engine-seam.sh` | Add: fail if `Sources/EngineBridge/` imports `AppKit`/`SwiftUI` (the “platform-free” assertion). |

**Acceptance:** `./scripts/check.sh` green (2291 tests); `./scripts/release-boundary-smoke.sh` unchanged against a rebuilt bundle; `swift build` shows zero `import AppKit` in `EngineBridge/`.

### 7.2 New Swift target: `BrowserBridge` (minimal, additive)

A new SwiftPM target (or a `CrabApp/`-internal module at first; promote to a target when it needs independent tests):

* Listens on `browser-bridge.sock` (`0600`, support dir). One connection; `protocol_version` handshake.
* `state_snapshot` → `AgentSurfaceState` → `BrowserSnapshot` payloads (existing functions, no new logic).
* `tab_action` / `page_read` / `page_act` / `wait_navigation` / `tab_observe` → the corresponding `WindowRegistry` seam, awaited on a non-main queue (the `@MainActor` hop stays *inside* Swift; Rust never sees a main-actor type).
* `event` / `activity` pushes → the existing reporter callables with `profileID`-scoped routing preserved.
* Timeouts: every method honours the Rust-supplied `timeout_ms`; on timeout Swift returns the honest-uncertainty shape (§5.4), never blocks.
* **Flag:** `CRAB_AGENT_BACKEND=swift|rust` (default `swift` until cutover), env-overridable both directions — the established fail-closed pattern from `RemoteDebugging.optedIn` (`EngineApplication.swift:45`). In `rust` mode, `AgentSurfaceHost.start()` is a no-op and `CrabApp` spawns `crab-agentd` (fork/exec of the bundled binary, support dir + `protocol_version` as argv/env), waits for `agent-surface.json` before the Agent panel reports ready. In `swift` mode, behaviour is byte-identical to today.

### 7.3 What does *not* change in Swift

`CefEngine/`, `Features/`, `UI/`, `TerminalKit/`, `Vendor/CefSwift`, workspace/history/downloads persistence, `SupportDirectory` resolution (including `CRAB_SUPPORT_DIR` scratch launches — the bridge socket follows it), profile isolation (§6 locked decision 4), and every `*-smoke.sh` gate.

---

## 8. Historical phased task list (superseded; not an active queue)

The task IDs below remain references for contract history and completed foundation work. Their ordering, staffing assumptions, Swift dependencies, dates, and cutover architecture are not current instructions. Use [MASTER-PLAN.md](../MASTER-PLAN.md) for active assignments and sequencing.

Sizes: **S** < 2 days · **M** 2–5 days · **L** 1–2 weeks. Chain `→` means “starts after”.

### Phase 0 — Seam hygiene (week 1)

| ID | Task | Size | Depends on | Acceptance |
|---|---|---|---|---|
| **T0.1** | Rust toolchain: `rustup` (stable), `Cargo.toml` workspace skeleton in `rust/` (no logic), `.github/workflows/rust.yml` CI lane (`cargo test`) beside the browser workflow | S | — | `cargo test` green (empty crates), CI lane green on PR |
| **T0.2** | Purge `NSView`/`CGRect` from `EngineBridge` per §7.1 (6 files + seam-gate update) | M | T0.1 (parallel) | `./scripts/check.sh` green; `grep -r "import AppKit" Sources/EngineBridge/` empty; boundary smoke unchanged |
| **T0.3** | Extend `scripts/check-engine-seam.sh`: (a) no `import AppKit`/`SwiftUI` in `EngineBridge`, (b) `AgentSurface` imported only by executables (today’s leaf rule, now checked) | S | T0.2 | Deliberately break (b) once: gate fails. Restore: gate passes. |

**Phase 0 exit:** `swift build` + `scripts/check.sh` + `cargo test` green; no behaviour change.

### Phase 1a — `crab-protocol` + golden fixtures (weeks 2–3)

| ID | Task | Size | Depends on | Acceptance |
|---|---|---|---|---|
| **T1a.1** | `crab-protocol`: `ToolResult`/`ToolProvenance`/`ToolCallOutcome`/`PageChange`, `ToolDescriptor` (schema as JSON text, §2.2), `SessionGrant`/`Capability` (10 raw values), `MCPToolWire` (`structuredContent` + prose pairing, `maximumMessageBytes`) | M | T0.1 | `cargo test` green; fixture decode/encode round-trips |
| **T1a.2** | `crab-protocol`: MCP wire (`MCPID`, `MCPValue`, `MCPError`, `MCPDecodeError`, `JSONRPCErrorCode`) + silence rule + current Swift numeric-ID normalization | M | T1a.1 | Fixture: blank/non-object/batch input → no output (not `-32600`); preserve actual Swift decoding: integral `1.0` normalizes to integer `1` below 2^53, fractional IDs remain doubles. The older lexical-identity claim contradicted `MCPID.init(any:)`; any future change requires a deliberate contract decision. |
| **T1a.3** | `crab-protocol`: `AgentSurfaceDiscovery` + `AgentStatus` (hand-written defaults), `AuditEntry` (Appendix D digests as test vectors), `InjectionSignal`, `PersonTurnWire`, `WorkPage` | M | T1a.1 | Audit digest vectors match Swift-computed hex for fixed inputs; missing-key discovery decodes as “no HTTP” |
| **T1a.4** | Golden fixtures: generate `tools/list` (current 69-name contract, Appendix A), `capabilities`, `SessionGrant` wire forms, discovery/status samples from a live Swift build; check into `rust/crab-protocol/tests/fixtures/`; consume from `Tests/AgentSurfaceTests/` in Swift | M | T1a.1–T1a.3 | Swift `AgentSurfaceTests` + Rust `cargo test` both decode the same files |

**Phase 1a exit:** the wire is pinned in code. No logic has moved; both languages agree on bytes.

### Phase 1b — Pure logic (weeks 3–5)

| ID | Task | Size | Depends on | Acceptance |
|---|---|---|---|---|
| **T1b.1** | `crab-agent::policy` — `PolicyEngine` verbatim (5 rules in order: scheme → rule 6 cross-check → grant → profile → L3), `toolCapabilities` table (Appendix A), `PolicyDenial`/`PolicyDecision` Codable wire shape (§4.3) | M | T1a.1 | Mirror of `PolicyEngineTests`: every tool covered; `open_tab file:` denied; `run` escalates nothing |
| **T1b.2** | `crab-agent::sessions` — registry, grants, approvals-aside-lifetime, CaMeL-lite page-value tracking, capacity 4 + 1 observer, refusal naming the holder | M | T1a.1 | Capacity refusal carries the live client list; observer can never approve into a writer |
| **T1b.3** | `crab-agent::audit` — append-only `audit.jsonl`, `AgentJournal`, `targetIDs` digests, `targetSelector` sanitise, millisecond timestamps | M | T1a.3 | `AuditLogTests` mirrored; no page text/URLs in any emitted line (property test) |
| **T1b.4** | `crab-agent::tool_catalog` — all 69 current descriptors + `validate*` parsers, split by family (§6.1) | L | T1a.1 | `ToolCatalogTests` mirrored; unknown tool → `-32601` path preserved |
| **T1b.5** | `crab-state` — IDs, `Workspace`/`Space`/`SidebarItem`/`Profile`/`History`/`Downloads`/`Settings`, `PaneLayout` + `PaneLayoutGeometry` (as `Rect`), `Undo` edits | M | T1a.1 (parallel with 1b.1–1b.4) | Model round-trips; geometry numbers match Swift tests |
| **T1b.6** | `crab-agent::browser_snapshot` — pure projections + provenance labels (`BrowserSnapshot.swift` port) | M | T1b.5 | Payload-by-payload diff vs Swift for seeded workspace fixtures |

**Phase 1b exit:** every side of the boundary that can be decided *without* a browser is decided identically in Rust, proven by mirrored tests. Nothing is served yet.

### Phase 1c — Bridge + vertical slice (weeks 6–8)

| ID | Task | Size | Depends on | Acceptance |
|---|---|---|---|---|
| **T1c.1** | Swift `BrowserBridge`: socket listener + `protocol_version` handshake + `state_snapshot` + `event`/`activity` pushes | M | T0.2, T1a.4 | Swift-only smoke: Rust test client round-trips a snapshot |
| **T1c.2** | Rust `crab-bridge`: client, version check, `state_snapshot` + `event` consume | M | T1c.1 | Reconnect on drop; version mismatch refuses with named versions |
| **T1c.3** | `crab-agent::dispatch` for **one family**: `list_windows/list_spaces/list_tabs/get_tab/get_active_context/list_profiles/search_history/list_downloads/capabilities/get_journal` (the read/bridge set) via `state_snapshot` + `tab_observe` | M | T1b.4, T1b.6, T1c.2 | `crab exec list_tabs` green through Rust on `CRAB_AGENT_BACKEND=rust`; audit digests in `audit.jsonl` |
| **T1c.4** | Add `open_tab/navigate/wait_for_navigation/close_tab/get_page_text` (the act→wait→read loop) + bridge timeout/cancel semantics (§5.4) | L | T1c.3 | Live CEF round-trip; timed-out act reports unknown-outcome; no hang on client disconnect |

**Phase 1c exit (the milestone that matters):** an agent can list, open, wait, and read a page *through the Rust server* against a real CEF tab. If this slice works, the architecture is proven; the remaining work is breadth.

### Phase 1d — Full surface + cutover (weeks 9–12)

| ID | Task | Size | Depends on | Acceptance |
|---|---|---|---|---|
| **T1d.1** | Remaining `page_read` + `page_act` families (console/screenshot/DOM/outline/handles/table/grep/field/frames/point/waits/click/type/fill/check/set_field/upload/press_key/scroll/select/dialog/surfaces) | L | T1c.4 | Each family’s `*-smoke.sh` green on `rust` (field, frame, fullpage, native-surfaces) |
| **T1d.2** | Tab/nav families (`open_split/close_split/close_tabs/pin/move/reload/stop/back/forward/zoom/pane_width/restore`), `run` executor (hop-by-hop policy union + `authorizeRunSteps` semantics) | L | T1d.1 | `AgentVerbSurfaceTests` mirrored; `run` cannot escalate |
| **T1d.3** | Cooperation/person/work (`get_cooperation`, `select_page_session`, `get_person_turns`, `answer_turn`, `submit_work`, `list_work`, `ask_user`, `request_permission`, `report_activity`) incl. page-session routing + `noPageSession`/`wrongConversation` refusals | L | T1d.1 | `PageSession*Tests` + `CooperationAuthorityTests` mirrored; private pages never read |
| **T1d.4** | Tier-2 HTTP (routes §Appendix E, SSE, token lifecycle, kill switch) + read-only observer socket + `AgentEventBroadcast` profile routing | L | T1d.1 | `AgentHTTPBoundaryTests` mirrored; `release-boundary-smoke.sh` green on `rust` |
| **T1d.5** | Rust `crab-mcp` + `crab` binaries (subcommands `mcp/tools/exec/run/repl/status/doctor[--reclaim]`, `@file`/`FileValue`, read-only flags, exit codes `0/1/2/3`) | M | T1d.4 | `doctor-smoke.sh`, `read-only-smoke.sh`, `install-cli.sh` green against Rust binaries |
| **T1d.6** | Cutover: `CRAB_AGENT_BACKEND=rust` default; update `scripts/bundle.sh`, `scripts/release-threat-review.sh` (name `crab-agentd` + bridge socket), `RELEASE-THREAT-MODEL.md`; full `scripts/local-smoke.sh` on both backends | M | T1d.1–T1d.5 | Local smoke green on both backends; threat gate green on the new-process bundle |
| **T1d.7** | Delete `Sources/AgentSurface/` + Swift `AgentSurface` target + Swift `crab-mcp`/`crab` builders; update `check-engine-seam.sh` + `Package.swift`; update `AGENT-SURFACE.md` (add a “as built” note naming the Rust host) | M | T1d.6 | `scripts/check.sh` green without `AgentSurface`; no importer left behind (`grep -r "import AgentSurface"`) |

**Phase 1d exit:** `CRAB_AGENT_BACKEND=rust` is the default, the full smoke matrix is green, and the Swift surface is gone.

---

## 9. Test & verification matrix

### 9.1 Test equivalence rule

A Rust compatibility test is useful when it asserts the **same fixture → same output** (bytes, digests, decision) rather than the same code structure. Restructuring idioms is expected; changing an asserted wire value requires an explicit contract decision and fixture review (cf. §4). The old statement that `FeaturesTests` would remain as a permanent Swift bridge-provider suite is withdrawn; tests for replaced application behavior move with the Rust implementation as specified by [MASTER-PLAN.md](../MASTER-PLAN.md).

Counts to track: today `scripts/check.sh` gates on 2291 executed tests (1009 XCTest + 1282 swift-testing) via `scripts/test-count.sh`. After T1d.7 the gate counts Swift + Rust executed totals. Suite-per-family ownership during the migration is in §2.5.

### 9.2 Live verification (the boundary is proven live, not only in unit tests)

Run against a `CRAB_AGENT_BACKEND=rust` bundle (in addition to per-task acceptance):

| Gate | Proves |
|---|---|
| `scripts/check.sh` | Seam (incl. new no-AppKit + leaf rules), build, all tests |
| `scripts/doctor-smoke.sh` | Holder naming, refusal, reclaim, next `exec` succeeds |
| `scripts/read-only-smoke.sh` | Observer lists tabs, `open_tab` denied `act:tabs(own)`, both named in status |
| `scripts/field-smoke.sh`, `frame-smoke.sh`, `fullpage-smoke.sh`, `native-surfaces-smoke.sh` | Field round-trip (digest, not value), OOPIF, clamps/truncation honesty, chooser/auth surfacing |
| `scripts/van-surface-smoke.sh` | VAN-shaped create/read/write/verify/delete without CDP |
| `scripts/cdp-honesty-smoke.sh` | CDP off/on/attached/detached all reported honestly; `capabilities.unmediated_devtools` |
| `scripts/release-boundary-smoke.sh` | Tier-2/CDP off by default, loopback-only, 401 on tokenless/bad-token, `file:` refused, cross-profile refused, audit digests-only, token absent from discovery/status/audit |
| `scripts/browser-task-smoke.sh` (CI, `.github/workflows/browser.yml`) | Read → click → verify → file-in → chooser-declined → close, no leaked tabs/processes/page text |
| `scripts/install-page-smoke.sh` | Fresh-install doctor/capabilities/page-loop/reclaim/quit |

### 9.3 Release gates touched

* `scripts/release-threat-review.sh` + `RELEASE-THREAT-MODEL.md`: name `crab-agentd`, `crab-mcp`, `crab` binaries, the bridge socket path, and any new persisted file — or the release fails by construction.
* `scripts/check-log-hygiene.sh`: re-run against Rust (`tracing`) output; the “no page text/URLs” rule applies in both languages.
* Log/audit hygiene: the audit *file* is format-stable; the log *category* is new. Both must pass a page-text-absence assertion (existing pattern: `DiagnosticsExportTests`-style forbidden-fields test, §9.1).

---

## 10. Historical rollout & rollback proposal

1. **Flag.** `CRAB_AGENT_BACKEND` defaults to `swift` until T1d.6. Every smoke above runs on both values during 1d. A release notes line records which backend the bundle defaults to.
2. **First Rust-default release.** `scripts/bundle.sh` embeds `crab-agentd` + `crab-mcp` + `crab` (Rust) beside the app (the existing `crab`/`crab-mcp` embedding pattern). `crab doctor` reports the backend version in its output so a support conversation never has to guess which server answered.
3. **Rollback.** `CRAB_AGENT_BACKEND=swift` restores today’s behaviour with no data migration (nothing Rust-only was ever persisted except `audit.jsonl`/`agent-status.json`, which Swift readers tolerate by the same missing-key rule as discovery §4.2). Rollback after T1d.7 (Swift surface deleted) is a tag revert, not a data revert — state it in the release notes.
4. **No silent dual-run.** Exactly one backend is listening at a time. Starting `crab-agentd` while Swift’s host is up (or vice versa) is refused by socket-path ownership — the second starter gets the holder’s identity, the same refusal a second `crab exec` gets today.

---

## 11. Historical risks, estimates, and open decisions

Risk observations may still be useful, but assigned owners, toolchain assumptions, non-goal mitigations, dates, and open-decision defaults below were written for the withdrawn Swift-browser architecture. Re-evaluate them against [MASTER-PLAN.md](../MASTER-PLAN.md) before acting.

### 11.1 Risk register

| ID | Risk | Likelihood / impact | Mitigation (where) | Owner |
|---|---|---|---|---|
| R1 | Soft-contract drift between Swift and Rust (snake-case keys, hex casing, timestamp formats, sorted keys) | High / High | Golden fixtures first (T1a.4); CI decodes them in both languages | Executor |
| R2 | `AgentSurfaceHost.dispatch` (6k lines) hides a behaviour the tests don’t pin | Medium / High | Vertical slice (T1c.4) *before* breadth; keep Swift host alive until 1d green | Executor |
| R3 | Bridge becomes a second public attack surface | Low / Critical | `0600` AF_UNIX in support dir, `protocol_version`, no TCP; threat-model gate names it (§9.3); §5.1 | Executor + repo owner (review) |
| R4 | Rust ↔ Swift concurrency mismatch (async socket vs `@MainActor`) | Medium / Medium | Bridge is request/response with timeouts (§5.4), never shared memory; disconnect cancels in-flight acts | Executor |
| R5 | Tool-call timeout ambiguity (input delivered, reply lost) | Medium / Medium | Reuse today’s honest-uncertainty wording (`CrabCLI/main.swift:74`); never retry `page_act` automatically; `verify` levels from `PageChange` | Executor |
| R6 | SSE / event fan-out races (profile-scoped broadcast, bounded back-pressure) | Medium / Medium | Port `AgentEventBroadcast` + `HTTPEventStream` semantics as one task (T1d.4), prove with `capacity-smoke.sh` | Executor |
| R7 | Scope creep into CEF/GUI (“while we’re in Rust…”) | Medium / High | Non-goals §1.3; CEF moves only in a follow-on plan after this slice is green | Repo owner (scope gate) |
| R8 | No Rust toolchain on this machine (`cargo` absent, Swift 6.0.3 present) | Certain / Low | `rustup` as T0.1; CI lane added before any Rust logic lands | Executor |
| R9 | A second, subtler drift: `BrowserSnapshot` provenance mis-labelled after port | Low / High | Provenance comments carried as spec (§6.1); fixture payloads carry provenance; `AgentSurfaceTests`-mirrored assertions on each read family | Executor |
| R10 | Windows/Linux claims slip into release notes prematurely | Low / Medium | §1.3 non-goal + §6 “macOS only in doc” note; `D2` explicitly deferred | Repo owner |

### 11.2 Open decisions (non-blocking for 1a–1c)

| ID | Decision | Options | Default in this plan | Owner + needed by |
|---|---|---|---|---|
| D1 | Who spawns `crab-agentd` | (a) `CrabApp` forks the bundled binary · (b) `crab doctor` starts it on demand | (a) — reuses “app publishes discovery before any client connects” ordering | Repo owner · by T1c.1 |
| D2 | Bridge transport on Windows | `AF_UNIX` (10 1803+, ACLs) vs named pipe | Deferred to the Windows-backend plan; macOS `AF_UNIX` only here | Repo owner · after cutover |
| D3 | `crab doctor` UX for the new binary wrapper | Keep exit `0/1/2/3` + `--reclaim` semantics identical | Keep identical (§4.2) | Executor · T1d.5 |
| D4 | Fixture generation tooling | Check in Swift-generated JSON vs generate in CI | Check in (reviewable diffs) | Executor · T1a.4 |

### 11.3 Estimate

| Phase | Weeks (1 engineer) | Contents |
|---|---|---|
| 0 — seam hygiene | 1 | T0.1–T0.3 |
| 1a — protocol + fixtures | 2 | T1a.1–T1a.4 |
| 1b — pure logic | 3 | T1b.1–T1b.6 |
| 1c — bridge + vertical slice | 3 | T1c.1–T1c.4 (the milestone) |
| 1d — full surface + cutover | 4 | T1d.1–T1d.7 |
| **Total to Rust-default** | **~13 weeks** | Variance is the tool-family tail (T1d.1–T1d.3), not the protocol core |

Historical staffing note (withdrawn): the former two-engineer estimate assumed one Rust engineer and one Swift bridge engineer over roughly 8–9 weeks. There is no Swift-bridge staffing lane in the active program. The risk observations about underestimated tool families may still be useful, but estimates and ordering here are stale.

---

## Appendix A — Tool catalogue (69 tools; map: PolicyEngine.toolCapabilities)

**Read / browser model** (`read:sidebar`, 12): `list_windows` · `list_spaces` · `list_tabs` · `get_tab` · `get_active_context` · `list_profiles` · `search_history` · `list_downloads` · `wait_for_navigation` · `wait_for_load_state` · `capabilities` · `get_journal`

**Page reads** (`read:page`, 15): `get_page_text` · `get_console` · `screenshot` · `get_distilled_dom` · `get_dom_outline` · `get_element_handles` · `read_table` · `grep_page` · `get_dialog` · `get_surfaces` · `get_field` · `list_frames` · `element_at_point` · `wait_for_selector` · `wait_for_content_quiet` · `wait_for_rows`

**Page acts** (`act:page`, 21 incl. dialog/surface control): `click` · `click_at` · `type_text` · `fill` · `check` · `set_field` · `press_key` · `scroll` · `scroll_into_view` · `select_option` · `handle_dialog` · `cancel_surface`

**Tab acts** (`act:tabs(own)`, 14): `open_tab` · `open_split` · `close_split` · `navigate` (scheme-gated, §4.3) · `close_tab` · `close_tabs` (limit 50) · `pin_tab` · `move_tab` · `reload` · `stop` · `go_back` · `go_forward` · `set_zoom` · `set_pane_width` · `cycle_pane_width` · `restore_last_closed`

**Person / work** (`ask:user`, 7 + `read:sidebar` adjuncts): `ask_user` · `request_permission` · `report_activity` · `get_person_turns` · `answer_turn` · `submit_work` · `list_work` · `get_cooperation` · `select_page_session` (`act:page` — session-level change, observer cannot hold it)

**Credentials / files**: `fill_secret` (`use:secret` + origin==live-tab-origin) · `upload_file` (`upload:file` — inbox name only, never a path)

**Special**: `run` (`read:sidebar` — weakest mapping on purpose) · `get_cooperation` (`read:sidebar`)

Slim profile (`slimNames`, 10 core verbs): `list_tabs` · `open_tab` · `navigate` · `get_page_text` · `get_element_handles` · `click` · `fill` · `press_key` · `wait_for_load_state` · `wait_for_navigation`. Tool-search hosts additionally mark `get_cooperation`, `list_tabs`, `get_page_text`, `get_element_handles`, `click` always-loaded (crab). Both profiles are catalogue *filters* (intersection with the grant), not separate code paths (`ToolCatalog.swift:887-909`).

## Appendix B — Event vocabulary (`AGENT-SURFACE.md` §5)

`tab_created` · `tab_closed` · `navigation_started` · `navigation_finished` · `load_failed` (carries refusal-vs-failure) · `title_changed` · `download_started` · `space_changed` · `agent_action_completed`. Each carries its own provenance (`appState` for `tab_closed`/`space_changed`; `pageContent` for the six page-authored ones) and its `profileID` for delivery routing (`AgentEvents.swift`). Notifications never grant access; receiving `notifications/crab/person_turn` (`pt_*`) selects a conversation without live page control (`select_page_session(turn_id:)`).

## Appendix C — JSON-RPC error codes (`MCPProtocol.swift`)

`-32700` parse error (only code allowed a `null` id) · `-32601` method not found · `-32602` invalid params (e.g. `tools/call` without a name) · `-32603` internal error. `-32600` (invalid request) is **deliberately never used** (§4.1 silence rule).

## Appendix D — Audit digest specification (normative)

```
argumentsDigest = hex(SHA256( "crab-audit-v1"  ‖ 0x00 ‖ tool ‖ 0x00 ‖ join(0x00, sorted "key=value") ))
valueDigest    = hex(SHA256( "crab-audit-value-v1" ‖ 0x00 ‖ value ))
```

* `‖` is concatenation; `0x00` is the separator (`["ab":"c"]` vs `["a":"bc"]` must differ).
* Sorting is by key (lexicographic); digest depends on the *set* of arguments, not dictionary order.
* Both are **correlation IDs, not MACs** — not security primitives. Their purpose is “were these two calls the same call?” without storing the ammunition.
* `targetSelector`: cap 256 scalars, control chars → space, collapse whitespace runs; empty → `nil`.
* `timestamp`: truncated to the millisecond the on-disk ISO-8601 form carries, so `entry == decode(encode(entry))`.

## Appendix E — Tier-2 HTTP routes & validation (`LoopbackHTTPServer.swift:614`)

| Method | Path | Behaviour |
|---|---|---|
| `GET` | `/healthz` | `200` empty body, no information, **no auth** — the one path that needs none |
| `POST` | `/mcp` | One JSON-RPC message; `Content-Type: application/json` required; `MCP-Protocol-Version` header per-request (no server memory across requests); Bearer `Authorization` required |
| `GET` | `/mcp` | Server-to-client SSE stream (`text/event-stream`) carrying the §5 vocabulary to that session’s profile |
| `DELETE` | `/mcp` | Terminate the session |

Validation (`HTTPRequestValidator.swift`): `127.0.0.1` bind refused otherwise; origin-form target only; percent-decode exactly once; bearer compared constant-time; **401 without a token; token valid but insufficient for the tool is a tool-level denial, not a 401**. The four non-negotiables (loopback-only, token required, no CORS header, no chunked bodies) are verified with raw requests against a running build — preserve all four in Rust (no framework that auto-adds any of them; hand-rolled HTTP stays hand-rolled).

## Appendix F — ID vocabulary

§4.4. Minting: `"prefix_" + UUID().lowercased()`; session IDs (`as_*`) seeded from `AgentToken.hex` (`AgentSessions.swift:59-61`).

## Appendix G — Scripts touched by this slice

Defer/adapt at cutover (T1d.6–T1d.7); all must stay green on both backends until then:

| Script | Change |
|---|---|
| `scripts/check.sh` | Add `cargo test` + gate on combined count (§9.1) |
| `scripts/check-engine-seam.sh` | Add the two new assertions (T0.3) |
| `scripts/bundle.sh` | Embed Rust `crab-agentd`/`crab-mcp`/`crab` beside the app |
| `scripts/release.sh`, `scripts/release-threat-review.sh`, `RELEASE-THREAT-MODEL.md` | Name new binaries + bridge socket |
| `scripts/install-cli.sh` | Link Rust `crab` (same `~/.local/bin` contract) |
| `scripts/update-feed.sh` | Unchanged (app update only) |
| `*-smoke.sh` (all §9.2) | No change except running against both `CRAB_AGENT_BACKEND` values |
| `scripts/run-smoke.sh`, `scripts/capacity-smoke.sh`, `scripts/session-isolation-smoke.py`, `scripts/native-controls-smoke.py` | No change; part of the matrix |

## Appendix H — Glossary

* **Session** (`as_*`): one transport connection + its grant. **Page session** (`ps_*`): one tab’s durable chat thread, outlives connections. **Person turn** (`pt_*`): one ask/answer. Never conflate them.
* **Grant**: the set of capabilities a session holds. **Capability**: one entry in the §4.3 vocabulary.
* **Browser bridge**: the new private Swift↔Rust channel (§5). Not the agent socket; not TCP; not public.
* **Backend flag**: `CRAB_AGENT_BACKEND=swift|rust`. “Backend” here means the agent-surface implementation, not the render engine.
* **Golden fixture**: a committed JSON file both languages decode and diff (§9.1).
