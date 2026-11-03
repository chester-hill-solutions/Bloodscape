# Agent-surface plan — BrowserOS neo, FIELD-NOTES-11/12, and Stow-s3

Status: **draft for review, 2026-11-02.** No task below is started. This note started as a BrowserOS
teardown; it is now the consolidated plan for the agent surface, with the two field sessions and the
Stow-s3 assessment folded in. It is a sibling to [`MASTER-PLAN.md`](../MASTER-PLAN.md), not a
replacement: if it is accepted, its P0 rows fold into MASTER-PLAN §3 as **WS-J … WS-Y**, and its
decisions join §2.

Source: <https://browseros.com/>, <https://docs.browseros.com/>, the public repo
<https://github.com/browseros-ai/BrowserOS> (14.2k stars, 1.5k forks, AGPL-3.0, Felafax Inc.,
Y Combinator, pushed 2026-11-02), and the parts of its source that define the agent surface:
`packages/browseros-agent/packages/browser-mcp/src/tools/registry.ts`,
`.../src/response.ts`, `.../src/tools/register.ts`,
`.../crates/browseros-mcp/src/tools/{credentials,act,snapshot,run,diff}.rs`, and
`skills/browseros-neo/SKILL.md`.

Stow-s3 sources: <https://stow.chesterhillsolutions.ca>, <https://stow.chesterhillsolutions.ca/docs/>
and <https://github.com/chester-hill-solutions/stow-s3> (v0.3.3, Apache-2.0).

Field evidence: [`FIELD-NOTES-11.md`](../FIELD-NOTES-11.md) (Drive/Docs from a one-shot client) and
[`FIELD-NOTES-12.md`](../FIELD-NOTES-12.md) (a 57k-row table extraction).

What this note is **not**: a competitive teardown for its own sake, a request to fork Chromium, or a
proposal to weaken the authorization boundary. Several of BrowserOS's choices are the opposite of
ours on purpose; those are named in §9 so nobody "fixes" them by accident.

---

## 0. The one-paragraph version

BrowserOS neo proves the thesis CrabScape already holds — agents need a real browser with real
logins — and it proves that the **agent surface**, not the browser chrome, is the product. Its
surface is 17 tools built around one composite call (`run`), an accessibility snapshot with refs, an
automatic diff after every action, and a `SKILL.md` that teaches the agent etiquette. It is free,
open source, multi-platform, and it ships one-click MCP install for six harnesses. CrabScape is
ahead on the boundary (token-required loopback, capability grants, digest-only audit, provenance,
CDP off by default) and behind on composition, retrieval economics (including row-aware bulk reads),
control-surface truthfulness, session capacity, onboarding, and legibility. The plan below closes the
second gap without giving up the first, and adds one optional seam: Stow-s3 as the release origin and
an artifact backend, with the local filesystem as the default.

---

## 1. What BrowserOS gets right, with the evidence

| # | Observation | Evidence | Why it matters to us |
|---|---|---|---|
| 1 | **`run` is the primary tool; granular tools are the fallback.** One bounded script composes snapshot → act → verify, bulk extraction and helper reuse in a single call. Hard 30 s cap, no `fetch`/`require`/`document`; page access is `page.snapshot` / `page.read` / `page.grep`; `evaluateInPage` is the explicit last resort. | `skills/browseros-neo/SKILL.md`; `browser-mcp/src/tools/run.ts` | This is the direct fix for FIELD-NOTES-11: a menu opened by one `crab exec` is gone before the next. Composition must happen server-side, in one call. |
| 2 | **Every action returns a settled diff**, with `diff: "summary" \| "none" \| <number>`. | `browser-mcp/src/response.ts` (`includeDiff`, `appendDiffPostAction`); `tools/diff.ts` | Verification is free; the model does not reflexively re-snapshot. It also returns menu items that appeared after a click. |
| 3 | **Snapshot is an accessibility tree with `[ref=eN]` handles**; `act` drives by ref and batches a whole form with `fields[]`. | `tools/snapshot.ts`, `tools/act.ts` | Our handles already exist (`get_element_handles`); the missing half is batch + readback. |
| 4 | **Reading is token-shaped**: `read` → markdown, `grep` searches without returning the page, oversized results become a file path. | `tools/read.ts`, `tools/grep.ts`, `response.ts` | Our `get_page_text` returns inline up to 32 kB and `screenshot` returns base64 **inside JSON** — the largest avoidable token sink we have (`AgentSurfaceHost.swift:1338`). |
| 5 | **One endpoint, one click per harness.** Writes a single `browseros-neo` MCP entry into Claude Code, Codex, Cursor, OpenCode, Antigravity, VS Code and Zed; migrates old names automatically. | `docs.browseros.com/neo/mcp.md` | Our `AgentMCPConfiguration` is copy-paste + a Cursor deeplink. The browser should install its own integration. |
| 6 | **A shipped agent skill.** 150 lines of etiquette: core loop, tool choice, stale refs, wait on the thing not the clock, failure recovery, "never fall back to another browser tool". | `skills/browseros-neo/SKILL.md` | We have `AGENT-SURFACE.md` for developers. The agent needs its own document. Cheapest high-leverage change on this list. |
| 7 | **Human help is a protocol, not a chat question.** `request_human_help(kind: "login")` blocks, shows in the cockpit, notifies the OS, lets a person take over the tab and hand control back; `await_human_help` is the polling form. | SKILL.md; `credentials.rs` (`list_guidance`) | Our `ask_user` already blocks and already has a pending-request surface. We need kinds, a resume hint, attention, and takeover — not a second tool. |
| 8 | **Tab ownership is visible and cheap**: each agent's tabs are a colored group named after the agent; closing the session closes the group; the agent can read user tab titles/URLs for context but defaults to its own tab. | `docs.browseros.com/neo/tabs-and-isolation.md` | Our agent space already isolates; it is not legible at a glance. Trust is a UI affordance as much as a policy engine. |
| 9 | **Replay is the trust feature**: DOM-fidelity recording, per-tab time origin, action timeline synced to the scrubber, everything in `~/.browserclaw/`. | `docs.browseros.com/neo/audit-and-replay.md` | Our audit is digest-only (correct for forensics) and invisible to a person. A timeline is the missing human-legible layer. |
| 10 | **Packaging is distribution**: brew cask, dmg/exe/AppImage/deb, three platforms, comparison pages for fourteen competitors. | README; browseros.com/compare | We have a notarization blocker (A1) and no cask. The lesson is not "go multi-platform"; it is "make install a one-liner where you do ship". |

### What their surface actually is

The TypeScript `browser-mcp` registry exposes **17 tools**:
`tabs`, `tab_groups`, `history`, `navigate`, `snapshot`, `diff`, `act`, `download`, `upload`,
`read`, `grep`, `screenshot`, `pdf`, `wait`, `windows`, `evaluate`, `run`.
The Rust `browseros-mcp` crate adds `credentials`, `payment_cards`, `sensitive`, `browser_profiles`,
`viewport`, `page_creation`, `download`, `upload`, `pdf`, `target_output_schema`.
Their changelog records the consolidation: v0.41 shipped "~20 new tools (54 total)"; v0.46 says the
surface was "rebuilt from the ground up" and is now "tighter". They added and then pulled back
Skills, Soul and Memory in the same window. **The lesson is not 54 tools; it is that the surface was
consolidated around a composite call and a skill.**

### Where we are already ahead (do not trade this away)

- Loopback endpoint requires a token; read-only observer socket is a separate grant
  (`Sources/AgentSurface/AgentToken.swift`, `.plan/read-only-client.md`).
- Deterministic `PolicyEngine` + per-session `SessionGrant`, with denials audited.
- `AuditLog` stores a digest, never argument content; targets in the clear, page text never
  (`Sources/AgentSurface/AuditLog.swift`).
- Every read carries `provenance` (`appState` / `pageContent` / `agentAuthored`).
- CDP is off by default and disclosed when on; `capabilities.unmediated_devtools` tells the agent
  what is unaudited.
- `undo`/`explain_last_action` are specified in `AGENT-SURFACE.md` and the undo stack exists (the
  tools are not built yet); a person-only terminal; `cancel_surface` never supplies a path or
  credential.
- One writer, one session, one audit trail; a second read-only socket instead of multiplexing.

BrowserOS's public docs describe a loopback HTTP endpoint with no token handshake, ownership as "a
label, never a barrier", and tools that store and fill passwords and payment cards. That is a
different product with a different risk budget. Our boundary is the moat; the plan makes it
*legible* rather than removing it.

### 1.1 FIELD-NOTES-11, rolled in

[`FIELD-NOTES-11.md`](../FIELD-NOTES-11.md) is the live evidence for most of this plan: a Drive/Docs
job driven entirely through one-shot `crab exec`, where the work was minutes and the retries were the
session. Its §14 asks five things of the browser: one is already the core of WS-J/WS-K (menu
lifetime), one is WS-M1 (a download verb), and three are new work (R1 pane width, R3 file ids, R4
canvas honesty). Four more fixes come from the session's other sections (R2 clipping, R5 keyboard,
R6 CLI envelopes, R7 connection resilience). The traceability is:

| FIELD-NOTES-11 finding | Ask (§14) | Where it lands | New work? |
|---|---|---|---|
| §3 A menu does not survive the next `crab exec` | Menu lifetime across calls | **WS-J** `run` + **WS-K** `change.added` | No — already the acceptance case. A grace period is rejected; composition is the fix. |
| §4 `Download` silently does nothing; §6 temp dotfiles vanish | A download verb that waits and returns a path | **WS-M1** | Yes — expanded below |
| §5 No `href`/file id in the DOM read; clipboard round trip | File ids in the read surface | **WS-R3** attribute passthrough | Yes |
| §1 Row ⋮ is off-screen at 489 px; only four width presets | Pane width as a number | **WS-R1** custom width | Yes |
| §7 A Docs body is canvas, but reads look successful | Say "canvas-rendered" instead of returning chrome | **WS-R4** text-source signal | Yes |
| §1 The cause was only visible in a screenshot | — | **WS-R2** visibility/clipping on element reads | Yes |
| §9 `press_key` cannot focus a row; `option` refused though advertised | — | **WS-R5** keyboard/focus truthfulness | Yes |
| §10 Two output envelopes, both easy to mis-parse | — | **WS-R6** CLI JSON ergonomics | Yes |
| §11 Transient timeouts; stale-bundle banner on every call | — | **WS-R7** read retry + one actionable mismatch line | Yes |
| §5 Clipboard lags the click | — | **Not solved with a clipboard tool** (deliberate exclusion, §9); solved by R3 | No |
| §8 Regex leaks in `.docx` XML | — | Client-side parsing; belongs in the skill/field note, not the browser | No |
| §11 Long shell sequences get backgrounded | — | **WS-J** reduces the number of calls; keep one tool call per step | No |
| §2 Screenshot pixels → `click_at` points | — | Already documented by `css_width`/`css_height`; prefer handles, which are CSS points | No |
| §12 ~20 min of retries | — | The measurement baseline in §5 | No |

The new WS-R tasks are ordered by cost in the field session, not by implementation convenience:
pane width and visibility first (they cost the most attempts), then attributes, canvas honesty,
keyboard, CLI, and connection resilience.

### 1.2 Stow-s3, assessed

[Stow](https://stow.chesterhillsolutions.ca) is a Chester Hill Solutions project: an Apache-2.0,
embeddable, S3-compatible object store. It ships a Go module, a native S3 endpoint, TypeScript and
Python clients, a WebAssembly build, memory and filesystem backends, conditional writes
(`If-Match`/`If-None-Match`), multipart uploads, presigned URLs, range reads, quotas, and disposable
sessions with cleanup. It also ships a **`stow-s3` CLI** — `serve`, `doctor`, `mcp`, and
`workspace prepare / checkpoint / diff / handoff / export / import` — with native macOS arm64/x86_64
downloads at v0.3.3. The current release is v0.3.3; the TypeScript and Python clients are not yet
published to npm/PyPI; the native server is documented for "development and controlled private
deployments", not as a public CDN. Apache-2.0 is compatible with a closed-source app, so the licence
is not the constraint; maturity and the trust domain are.

Two limits matter for how we use it. The S3 surface is a deliberate subset: **no versioning, ACLs,
bucket policies, lifecycle rules, replication, notifications, tagging, object lock, S3 Select or
KMS-backed encryption**, so TLS and access control belong to the deployment. And workspace isolation
is **not an OS sandbox**; quotas apply to the object API, not to direct filesystem writes.

**Verdict: yes, but narrowly and seam-first.** Four roles fit; two do not.

| Candidate role | Fit | Risk | Verdict |
|---|---|---|---|
| **Release and update-feed origin** (MASTER-PLAN A3) | Strong: buckets + objects + conditional writes are exactly what a signed manifest and a DMG need; the release scripts can use `aws s3 cp --endpoint-url` or `curl --aws-sigv4`, so **no Swift dependency**; dogfoods the product | v0.3.3, "controlled private deployments"; a public binary origin is a different bar than a local bucket | **Do it, with a static fallback.** S1. |
| **Artifact backend for spillover, downloads and recordings** (WS-L2, M1, P4) | **Stronger than raw S3:** the `workspace prepare → checkpoint → diff → handoff/export` CLI maps to session artifacts and needs **no Swift S3 client** if the `stow-s3` binary is bundled; the filesystem backend can back it locally | Bundling adds a signed Go binary and a pre-1.0 workspace registry to the app; a network default would break the local-only promise | **Seam now, optional backend.** S0/S2. Default stays the local filesystem. |
| **Portable session handoff/export / team archive** (WS-S3) | Strong: `workspace handoff --archive` produces a verified portable bundle, which is exactly the "take this session's work to another machine" story; a team tier can bring its own bucket | Page content is involved; must be an explicit person action; needs DEC-B3 and DEC-B6 | **Later, opt-in only.** S3. |
| Browser/workspace storage | Poor: the browser's workspace is a document model (spaces, panes, tabs) with SQLite persistence, not a bag of objects | Rewrite risk for no user-visible gain | **No.** Use it beside the browser, not as its store. |
| An agent-facing `stow_*` tool | Poor: Stow ships an `mcp` command, but exposing it to the agent is a storage/exfiltration surface, the same reason upload is deferred (DEC-B5) | Security | **No.** The app may use the CLI internally; the agent may not. |
| Test fixtures | Good: a disposable bucket per test, cleaned up on exit | Adds a test-time dependency | **Yes, in integration tests only.** S4. |

**What Stow is not for.** It must not become the browser's storage engine, a required daemon in the
launch path, or a default network destination for page text, screenshots or recordings. CrabScape's
promise is that browsing data stays on the machine; Stow may hold *copies a person explicitly asks
for*, or serve *release artifacts that are already public*. Those are different trust domains and the
plan keeps them apart.

**Why the seam matters.** Stow's "agent workspaces" surface (prepare files, capture checkpoints,
compare changes, hand off work) is conceptually adjacent to our session artifacts and replay. It is
tempting to make Stow the artifact model outright. Don't: the browser needs a local store that works
with no daemon, no port and no credentials, and the default must stay that. A `ToolArtifactStore`
protocol with a local implementation and an optional Stow implementation gets the portability without
putting a pre-1.0 service in the critical path. The optional implementation can shell out to the
bundled `stow-s3 workspace` CLI, so the app never implements SigV4; the protocol keeps that choice
reversible.

### 1.3 FIELD-NOTES-12, rolled in

[`FIELD-NOTES-12.md`](../FIELD-NOTES-12.md) is the bulk-read counterpart to FIELD-NOTES-11. Eleven
found the browser *lying* about what it could do; twelve found the read surface **shaped for cells,
not rows**, and a session cap that a one-shot client cannot get through. A 57k-row, 124-table
extraction took ~45 minutes of reading, almost all of it the 1,000-handle ceiling. The traceability:

| FIELD-NOTES-12 finding | Ask (§13) | Where it lands | New work? |
|---|---|---|---|
| §1 Four slots consumed by idle MCP clients | Capacity that ignores idle clients | **WS-U1/U2** reserved CLI slot + idle lease | Yes |
| §2 `get_element_handles` is a cell reader: 1,000 handles = 100 rows | `read_table(selector, offset, limit)` | **WS-T1** row-aware table read | Yes |
| §3 Truncation drops the last row, silently | Whole rows at the boundary | **WS-T1/T4** row-index boundaries | Yes |
| §4 `nth-child` is per parent; `tfoot` matches every range | Row-aware read makes it moot | **WS-T1** | Yes |
| §5 `settled` is true while a postback swaps rows | Content-quiet signal | **WS-T3** | Yes |
| §6 `navigate` returns at the redirect, not the content | Content-quiet / navigation settled | **WS-T3** | Yes |
| §7 Authority changes abort an in-flight call | Hold authority for a read's duration | **WS-U3** read lease | Yes |
| §8 Closing heavy tabs wedges; agent tabs restore after a crash | Bulk close, teardown budget, ephemeral tabs | **WS-U4/U5** | Yes |
| §9 Rendered text caps at 32 KB with no offset | Offset/cursor on text reads | **WS-T2** | Yes |
| §10 Link handles do not carry `href` | `href`/attributes on handles | **WS-R3** (already) | No — confirmed by 12 |
| §11 CLI envelopes | One JSON object, errors on stderr | **WS-R6** (already) | No — confirmed by 12 |
| §12 57k rows, ~45 min of reading | — | The second measurement baseline in §5 | No |

The two field sessions together define the agent surface's real backlog: **compose** (J/K), **read
cheaply** (L/T), **don't starve the client** (U), **tell the truth** (R), and **onboard** (N/O).

---

## 2. Decisions required before build

Each needs a written answer and an owner before its workstream starts. Recommended defaults are
what the plan assumes.

| ID | Decision | Options | Recommended default | Consequence if changed |
|---|---|---|---|---|
| **DEC-B1** | Composite execution model | (a) declarative `steps[]` reusing existing tools; (b) JavaScript sandbox via JavaScriptCore; (c) both | **(a) now, (b) behind `execute:script` later** | (b) now adds a code-execution surface, a new capability, and a much larger test matrix. It also duplicates the policy boundary unless every helper re-authorizes. |
| **DEC-B2** | Diff source | (a) reuse `agentPageElements` before/after; (b) new engine `agentPageFingerprint`; (c) full DOM diff | **(a) for V1; measure, then (b) only if p95 overhead > 15 ms** | (c) is noisy and expensive; (b) is engine work for a read we can compose today. |
| **DEC-B3** | Replay content posture | (a) no replay; timeline only; (b) opt-in per-session a11y snapshots + screenshots; (c) full DOM recording | **(b)**, gated on a privacy test; (c) deferred indefinitely | (b)/(c) store page content on disk, which contradicts the digest-only audit stance. The decision must be explicit, scoped, and revocable — not a quiet side effect of a feature. |
| **DEC-B4** | Large-result spillover | (a) inline only; (b) session-scoped files, auto-deleted; (c) persistent files | **(b)**: `<support>/agent-out/<session>/`, `0600`, deleted on session end + orphan sweep at launch | (c) turns a read into a durable page archive; it needs the same privacy decision as replay. |
| **DEC-B5** | Local file upload | (a) not built; (b) only from a person-chosen folder; (c) arbitrary path with per-call approval | **(a) for now.** Upload is a data-exfiltration verb; BrowserOS ships it, we deliberately do not. | (b)/(c) need a new capability, a path allowlist, a confirmation surface, and a threat-model entry. Not in this plan's first release. |
| **DEC-B6** | Commercial frame | (a) free/OSS like BrowserOS; (b) paid one-time license; (c) free personal + paid team | **(c)**, pending the repo owner's answer to DEC-2 | Competing with free+AGPL on price is unwinnable. The paid surface is team policy, audit export, SSO, managed updates — our strongest asset. |
| **DEC-B7** | Connect board writes configs | (a) instruct only; (b) write configs after an explicit per-client confirmation, with backup | **(b)** | (a) leaves the install cliff exactly where it is. (b) is privileged: allowlist paths, atomic writes, preserve unknown keys, never write secrets. |
| **DEC-B8** | Stow-s3's role | (a) none; (b) release origin only; (c) release origin + optional artifact backend; (d) all of (c) plus team archive | **(c) now, (d) after DEC-B3/DEC-B6** | (a) leaves A3 on a generic static host. (d) makes a pre-1.0 service and a network store part of the product's trust story before either is proven. |
| **DEC-B9** | Stow surface and bundling | (a) scripts-only native S3; (b) bundle the `stow-s3` workspace CLI for session artifacts; (c) app-internal MCP client to `stow-s3 mcp`; (d) a hand-written Swift SigV4 client | **(a) for S1, (b) for S2.** No MCP exposure to the agent; no Swift S3 client unless bundling is refused | (b) adds a signed Go binary and a pre-1.0 workspace registry to the app; (c) puts storage on the agent surface; (d) is the most code and the least Stow leverage. |
| **DEC-B10** | Agent-tab persistence after a crash | (a) every agent tab is ephemeral; (b) only tabs the person explicitly kept persist; (c) all agent tabs persist (today) | **(b)** | (a) drops a tab a person deliberately kept; (c) restores the tab that wedged the app. The `workspace.json` restore set is the thing that has to change either way. |
| **DEC-B11** | Client capacity policy | (a) reserve one writer slot for short-lived CLI calls; (b) LRU-evict idle clients; (c) raise the cap | **(a) now; (b) as an opt-in `--idle-timeout` later** | (b) can evict a harness mid-session and lose tab ownership; (c) raises the resource bound without fixing the starvation. (a) is deterministic and visible in `crab status`. |
| **DEC-B12** | Read authority when it changes mid-call | (a) abort the read (today); (b) return the data with `stale_authority`/`document_changed`, and keep aborting writes | **(b)** | (b) means a read can return old bytes; it must be labelled and must never authorize a write. (a) is the current "try again" loop the field notes paid for. |
| **DEC-B13** | What "verified" means | (a) a delivered boolean; (b) delivered + DOM readback; (c) delivered + DOM + server/navigation, as explicit levels | **(c)**, with `none`/`dom`/`server`/`navigation` never collapsed | (a) is the silent-no-op bug. (b) still cannot tell a DOM value from the site's saved state. (c) is the only shape that lets an agent decide whether to retry. |
| **DEC-B14** | Element identity | (a) handles only; (b) handles + a synthesized key/selector; (c) full DOM path + shadow piercing | **(b) now, (c) for shadow DOM and frames** | (a) is the re-render/stale-handle class. (c) for everything is a selector engine; scope it to the surfaces that need it. |
| **DEC-B15** | Adversarial corpus | (a) local fixtures only; (b) local + a curated real-site set; (c) continuous live sites | **(a) now, (b) later** | (c) is flaky, slow and a privacy question; (a) catches the classes and runs in CI. |

---

## 3. Workstreams

Effort: **S** ≤ 2 days, **M** 3–5, **L** 6–10, **XL** > 10 (one engineer, including tests and gates).
Every task's "done" includes the gate and the smoke script named beside it; a task without a way to
fail is not done.

### WS-J — Composite execution (`run`) — P0

**Outcome:** a task that needs more than one step completes in **one** tool call, server-side, with
each step still authorized, audited and attributable. FIELD-NOTES-11's ⋮ menu interaction is the
acceptance case.

**Design (V1, declarative — DEC-B1a).**

```
run(
  steps: "<JSON array string>",
  stop_on_error: true,        // default true
  max_steps: 25,              // 1…50
  timeout_ms: 30000,          // 1…120000, total budget; a download step may need 60 s
  diff: "summary"             // none | summary | full
)
```

Each step: `{ "tool": "click", "arguments": { "tab_id": "si_…", "handle": "…" }, "label": "open menu" }`.

- Arguments arrive as `[String: String]` today (`AgentSurfaceHost.call`), so `steps` is a **JSON
  string**, not a nested array. This keeps one validation path: each step is parsed and passed
  through `ToolCatalog.validate(name:arguments:)` exactly as a direct call would be. Scalar values
  are normalised to their string form; the catalogue already parses numbers and booleans from strings.
- References between steps use a structured object, never string templating:
  `{"$ref": "steps.0.tab_id"}`. A `$ref` is resolved to a string **before** the step is validated, so
  the step still becomes a flat string map. The resolver reads only the JSON `data` of an earlier
  step, caps the path length, and refuses anything else. No page text is ever interpolated into an
  argument.
- **No nesting**: a step whose `tool` is `run` is refused before execution.
- **No blocking asks inside a run** in V1: `ask_user`, `request_permission`, `submit_work`,
  `get_person_turns`, `answer_turn`, `select_page_session` are refused as steps. A bounded run budget
  and a five-minute human question are incompatible; the agent asks outside the run.
- **Policy**: the envelope declares the **union** of its steps' static capabilities. A read-only
  session is refused a run containing any mutating step *before dispatch*, using the same
  `SessionGrant.mutating` test the read-only socket already applies. Target-level checks still run
  per step inside `perform`.
- **Audit**: one `run` envelope entry plus one entry per step under the step's own tool name. Add an
  optional `parentID` to `AuditEntry` (backward-compatible) so the envelope correlates its steps
  without storing step arguments. This is a threat-model change and is gated.
- **Result**: `{ status: ok|failed|timed_out|denied, steps: [{index, tool, ok, data, note, error}],
  elapsed_ms, failed_step?, change? }`. A budget running out is an **observation**, not an MCP
  error — the same rule `wait_for_navigation` already follows. `data` stays the step's JSON text.
- **Deadline**: add `run` to `Sources/CrabCLIKit/ToolCallDeadline.swift` as
  `min(125, timeout_ms/1000 + 5)`, not the 30 s default, so a 120 s run with a download step is not
  cut off by the client.
- **CLI**: `crab run --steps steps.json` (also `-` for stdin) and a `run {json}` line in the repl.
  `crab exec run steps=…` still works for a one-off.

**V2 (only if DEC-B1 later selects it):** JavaScriptCore sandbox with a `browser` object, no
`fetch`, no `document`, `evaluateInPage` behind `execute:script`. Same bounded budget. Do not start
it before V1 has a month of field use.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| J1 | Catalogue + schema for `run` in `ToolCatalog.swift` | `tools/list` advertises it; `validate` refuses bad JSON, > 50 steps, nested `run`, forbidden step tools, refs to future steps; unit tests | M | DEC-B1 |
| J2 | Executor seam in `AgentSurfaceHost` | Steps dispatch through the existing `perform` path; refs resolve; stop-on-error and partial results; total deadline; cancellation via `ctx.cancel` | L | J1 |
| J3 | Policy + read-only enforcement | `PolicyEngine` exposes the union; a read-only session is refused a mutating run before any step; a run of only reads is allowed | M | J2 |
| J4 | Audit + activity | Envelope + per-step entries; `parentID`; one in-flight activity row with `index/total`; no step arguments stored | M | J2 |
| J5 | CLI + skill + smoke | `crab run`; `scripts/run-smoke.sh` opens a fixture with a `<details>` menu, clicks summary then an item **in one run**, asserts the item action happened; FIELD-NOTES-11 walk repeated | M | J4 |

**Acceptance evidence to record:** the menu fixture passes in one call where six one-shot `exec`
calls fail; the same task's call count drops from 6 to 1; token count is recorded in this note. The
manual walk is FIELD-NOTES-11 §13: search → `set_pane_width` → rows → ⋮ → `Share` → `Copy link` →
export → parse. The smoke uses a local `<details>` fixture so it does not depend on Drive; the field
walk is recorded as a dated paragraph in this note.

**Stop-condition:** if any step can execute without its own capability check, or a read-only session
can reach a mutating step through `run`, do not ship it. The policy test must enumerate the whole
catalogue through `run`, not a sample.

---

### WS-K — Change readback (diff on act) — P0

**Outcome:** every page-mutating call says what changed, in bounded form, so verification costs no
extra call and a menu that opened is visible in the same result.

**Design.**

- **V1 source (DEC-B2a):** reuse `agentPageElements` (`Sources/BaseKit/AgentPageReading.swift:431`)
  before and after, with `maxHandles: 120`, ignoring boxes. This needs no engine change.
- **Key:** `role + "\u{1F}" + normalisedText(≤80 chars) + "\u{1F}" + ordinal`. Compare keys, not
  handles, because handles are only stable while the DOM is.
- **Settle:** after dispatch, poll the fingerprint until it is unchanged for two consecutive 50 ms
  reads, or 400 ms total. The wait is bounded and reported as `settled_ms`; it is not a bare sleep.
- **`PageChange`:** `{ url_changed, title_changed, document_changed, added: [...], removed: [...],
  counts, truncated, settled_ms }`. `document_changed` comes from `EngineTab.documentVersion`
  (`Sources/EngineBridge/EngineTab.swift:23`) and means **all prior handles are stale**; say so in
  `note`.
- **Envelope:** add `change: PageChange?` to `ToolResult` (`ToolCatalog.swift:25`). Optional and
  backward-compatible; `provenance` becomes `.pageContent` when `change` carries page-authored text.
- **Whitelist:** `click`, `click_at`, `type_text`, `fill`, `set_field`, `press_key`, `select_option`,
  `handle_dialog`. Navigation verbs report `document_changed` + URL but no structural diff.
- **Argument:** `diff: "none" | "summary" | "full"`, default `summary`. `none` skips both reads and
  costs nothing. Cap at 20 added + 20 removed, 120 chars each, 4 kB total; `truncated: true`.
- **Menu case:** after a `<summary>` click, the opened items appear in `added` with their handles, so
  the same `run` can click one. This is the pairing with WS-J.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| K1 | `PageFingerprint` + diff algorithm in `BaseKit` | Pure, unit-tested: added / removed / reordered / text-change / URL change / document change / caps | M | DEC-B2 |
| K2 | Capture + settle in `AgentSurfaceHost` | Before/after only for the whitelist; `diff:"none"` does no reads; `settled_ms` honest; a non-page tab is skipped, not failed | M | K1 |
| K3 | `ToolResult.change` + wire + provenance | Optional field; `.pageContent` when page text is present; no change on read tools; existing clients unaffected | S | K2 |
| K4 | Stale-handle signal | `document_changed` sets `handles_stale: true` and a note that says re-read; a test proves a pre-change handle is refused after | S | K3 |
| K5 | Smoke + menu acceptance + token measure | `scripts/diff-smoke.sh` on a local fixture; a click that opens a menu returns `change.added` with `role=menuitem` **and their handles**, so the same `run` can click one; the one-shot separate-call path is recorded as still failing (composition, not a grace period, is the fix); record median change bytes and added latency | M | K3 |

**Stop-condition:** if median `change` payload > 2 kB, or p95 added latency > 150 ms, default to
`summary` with a lower cap and re-measure before shipping. If the diff is noisy on ordinary pages
(more than 20 added on a single click), the key is wrong — fix the key, do not raise the cap.

---

### WS-L — Retrieval economics — P0

**Outcome:** reading a page costs a fraction of what it costs today, and a big result does not
consume the context window.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| L1 | `grep_page` | Literal search over the page's rendered text with context, `max_matches` 1…50, `frame_id`; returns `{matches:[{before, match, after}], total, truncated}`. **Literal only in V1**; regex is a later opt-in with a length cap and a match budget (ReDoS is a real risk). | M | — |
| L2 | File spillover (DEC-B4b) | `output: "inline" \| "file"` on `get_page_text`, `get_distilled_dom`, `get_element_handles`, `grep_page`, `screenshot`; files under `<support>/agent-out/<session>/`, `0600`, auto-deleted on session end + orphan sweep at launch; returns `{path, bytes, truncated}`; a test proves no file survives its session | M | DEC-B4 |
| L3 | Screenshot default | `screenshot` defaults to `output:"file"` and returns the path, not `imageBase64`; `output:"inline"` keeps today's behaviour for clients that need the bytes. Measure the token drop on the six-task suite. | S | L2 |
| L4 | Read as markdown | `get_page_text` gains `format: "text" \| "markdown"` (default `text` for compatibility); markdown is produced by the same extractor, not a second one | S | — |

**Stop-condition:** if a spill file outlives its session, is world-readable, or appears in
`DiagnosticsExport`, stop and fix before any other retrieval work.

---

### WS-M — File verbs — P1

**Outcome:** an agent can fetch a linked file and get a path back; the dead `download` capability
(`.plan/agent-surface-gaps.md` §C) becomes real.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| M1 | `download(url, filename?)` | Requires the `download` capability; http/https only; cookies from the agent profile (that is the point); filename sanitised (no separators, no leading dot, ≤120 chars); waits to completion with a 60 s cap; returns `{status, path, bytes, mime, timed_out}`; **a download that produces no file is `status:"failed"` with a reason, never a silent success**; writes to a stable path under `<support>/agent-downloads/<session>/`, not the engine's `~/Downloads/.com.chesterhillsolutions.*` dotfile, and `list_downloads` reports it; `download_finished`/`download_failed` events carry the path so `run` can wait; `scripts/download-smoke.sh` extended with a Drive-style `uc?export=download&id=…` URL | M | — |
| M2 | `navigate` to a download URL | When a navigation starts a download instead of a document, the result says `download_started: true`, reports that the old page remains, and does **not** claim a navigation; the path arrives via `download_finished` or a later `list_downloads` (FIELD-NOTES-11 §4: "navigate looks like it failed") | S | M1 |
| M3 | `pdf(tab_id, output:"file")` | Reuses the person's Save-as-PDF path; returns a path; `output:"inline"` is not offered | S | L2 |
| M4 | Upload | **Not built** (DEC-B5a). Recorded here so it is not quietly added: it needs a path allowlist, a confirmation surface, and a threat-model entry | — | DEC-B5 |

**Stop-condition:** a download path outside the session directory, a `file:` URL accepted, or a
filename containing a separator means stop.

---

### WS-N — Onboarding surface (skill + connect board) — P0

**Outcome:** a person installs, opens the app, clicks once per harness, and the agent is connected
and *knows how to behave* — without reading a doc.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| N1 | `skills/crabscape/SKILL.md` | ~150 lines, accurate to our tool names: core loop (`list_tabs` → `get_page_text`/`get_element_handles` → `click`/`type_text` → `run`), when to use `run`, stale handles, wait on the thing not the clock, provenance/untrusted page content, `ask_user` for a person-only step, `crab doctor` troubleshooting, "do not fall back to CDP or another browser". Reviewed against the catalogue by a test that greps every tool name it mentions | M | J1, K3 |
| N2 | Skill installer | `crab skill install [--global]` and a button in Agent Setup; writes `.agents/skills/crabscape/SKILL.md` plus per-client dirs **only when the dir already exists**; atomic write; never overwrite a modified file without a `.bak`; prints the paths it wrote | M | N1 |
| N3 | Connect board | Extend `AgentSetupClient` (`Sources/Features/AgentSetupClient.swift`) with Claude Code, VS Code, Zed, OpenCode, Antigravity; a `MCPClientInstaller` with one writer per client (CLI when present, config file otherwise); detects installed clients; shows the exact entry before writing; atomic write + backup; preserves unknown keys; idempotent; migrates `crab-browser`/old names | L | DEC-B7 |
| N4 | Connection verification | Reads `agent-status.json`/discovery and matches `clientInfo.name` to the row; a row flips to Connected only on a real MCP `initialize`, not on a config write; a "Check connection" button runs `crab doctor` semantics without taking the writer slot | M | N3 |
| N5 | First-run copy | The blank first run explains the two profiles and the one-click board in three steps; measured against `scripts/install-page-smoke.sh` | S | N4 |

**Client paths to verify at implementation time** (do not guess): Claude Code (`claude mcp add` or
`~/.claude.json`), Codex (`~/.codex/config.toml`), Cursor (`~/.cursor/mcp.json`, already supported),
VS Code (`mcp.json`, `"servers"` key), Zed (`~/.config/zed/settings.json`, `context_servers`),
OpenCode (`~/.config/opencode/opencode.json`, `mcp`), Claude Desktop (existing). Each writer gets a
golden-file test and a "preserve a file with unrelated keys byte-for-byte" test.

**Stop-condition:** if any writer cannot round-trip a config with unknown keys, or writes outside its
allowlist, do not ship that client's row. A corrupted user config is worse than a copy-paste setup.

---

### WS-O — Human handoff — P1

**Outcome:** when only a person can proceed (sign-in, one-time code, captcha, account choice), the
agent asks from inside the browser, the person is alerted, takes the tab, finishes, and hands back.

**Design.** We already have the hard half: `ask_user` blocks, `AgentRequest` parks a continuation,
`AgentActivityModel.pendingRequests` drives the bar, and `takeOverTab`/`toggleAgentPause` exist.
Do **not** add a second `request_human_help` tool; extend the one we have.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| O1 | `ask_user` gains `kind` and `resume_hint` | `kind: question \| login \| consent \| choice \| approval` (default `question`); `resume_hint` is agent-authored, shown under the prompt; backward compatible; wire + tests | S | — |
| O2 | Attention | When a pending request arrives and the app is not active: `NSApp.requestUserAttention(.informationalRequest)` + dock badge. No notification-permission prompt in V1; `UNUserNotificationCenter` is a later opt-in | S | O1 |
| O3 | Takeover | The request card gets **Take over**: focuses the agent's tab when it is in the agent space, pauses the agent, and shows **Hand back**; hand-back resumes and resolves the pending ask with the person's answer; a test proves a person tab is never focused | M | O1 |
| O4 | Login guidance in the skill | The skill says: a password field or a sign-in page means `ask_user(kind:"login")`, never guess; we do **not** store or fill credentials (unlike BrowserOS) | S | N1 |

**Stop-condition:** if takeover can focus a person tab or resume an agent the person did not pause,
stop. If the attention API needs an entitlement we do not have, keep the in-app badge only.

---

### WS-P — Legibility: cockpit, timeline, replay — P1 (replay gated by DEC-B3)

**Outcome:** a person can see who is working, on what, and what happened — without reading a log
file. This is the trust feature; the boundary is invisible until it is shown.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| P1 | `name_session` | Tool takes `label` (2–3 words), `category`, `summary` (PII-free); stored in `AgentActivityModel`; `AgentSessionBar` and the cockpit use the label; provenance `.agentAuthored`; a test proves it cannot carry a URL or page text unless the agent typed it | S | — |
| P2 | Cockpit on the new tab | Live sessions (client, label, current tool, **origin only**), pending requests, recent activity; data from `AgentActivityModel`; no new persistence; a test proves the default tile carries no page title or full URL | M | P1 |
| P3 | Session timeline | Per-session list of `AgentActivityEntry` with tool, target ids, outcome, duration; clicking a row reveals the tab; screenshots only when recording is on | M | P2 |
| P4 | Recording (DEC-B3b) | Opt-in per session: `manifest.json` + per-step fingerprint + optional PNG under `<support>/agent-recordings/<session>/`; `0600`; only agent-owned tabs (use `agentTabSessions` attribution); password values are never present because the read surface never returns them; auto-purge after 7 days; excluded from `DiagnosticsExport` | L | P3 |
| P5 | Scrubber | Timeline synced to step index; jump to step; per-tab time origin only if multi-tab recording lands | L | P4 |

**What we deliberately do not build:** full DOM replay. It is an XL, duplicates the browser's own
state, and stores far more page content than the trust story needs. A fingerprint + screenshot
timeline answers "what did it see and do" at a fraction of the cost and risk.

**Stop-condition:** if any recording contains a password field value, a person tab, or a URL from a
tab the session did not own, delete the feature, not the test. If purge cannot be proven, do not
ship recording.

---

### WS-Q — Distribution and positioning — P1

**Outcome:** install is a one-liner on the platform we actually ship, and the copy says what the
product is in the first sentence.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| Q1 | Notarized artifact | A1 in MASTER-PLAN: Developer ID + `notarytool`; `spctl -a -vv` says accepted on a clean Mac | external | A1 |
| Q2 | DMG + brew cask | `release.sh` builds a signed DMG; `Casks/crabscape.rb` with version/sha256; `brew install --cask crabscape` verified on a clean user account; `brew audit` clean | M | Q1 |
| Q3 | Landing copy | README/landing lead with "Your agents get their own browser. You keep yours." The boundary becomes the *proof* section, not the lede; three-step install; one-click connect; replay/timeline | S | — |
| Q4 | Comparison pages | Four honest pages: vs BrowserOS neo, vs Claude for Chrome, vs Playwright MCP, vs Cursor's browser. Include rows where we are behind (extensions, Windows/Linux, price) | M | Q3 |
| Q5 | Commercial frame | DEC-B6 answer written; if team tier: policy packs, audit export, SSO, managed updates — not a per-seat tax on the browser | S | DEC-B6 |

**Do not fake parity:** we are macOS-only and CEF-based (no Chrome extension API in the pinned
distribution — `ARCHITECTURE.md` §1). Say so. BrowserOS's three-platform badge is not a reason to
claim Linux support we do not test.

---

### WS-R — FIELD-NOTES-11 control and read-surface fixes — P0/P1

**Outcome:** the browser stops making the agent pay for facts the browser already has — whether a
control is clipped, what a row's file id is, whether a read found a body or only chrome, whether a
key actually reached the row. These are not BrowserOS-derived features; they are the field session's
own bill, and most of them are cheap.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| R1 | **Custom pane width** (FIELD-NOTES-11 §1, §14.4) | `set_pane_width` accepts `contain`, `1024`, `1280`, `1440`, or an integer **320…2400**; the value is persisted as `ContentPane.customWidth` beside the existing `PaneWidthMode` (`Sources/BaseKit/Window.swift:21`), with `.custom` as a new mode so the person's cycle command is unchanged; pane payloads report `width_mode` and `width_px`; workspace schema migration defaults `customWidth` to `nil`; a test proves a custom width survives relaunch and a value outside the range is refused. At 489 px the ⋮ is clipped; at 900 it is not. | M | — |
| R2 | **Visibility and clipping on element reads** (FIELD-NOTES-11 §1) | `get_element_handles` and `get_dom_outline` report `in_viewport: bool` and `is_clipped: bool` per element (box vs viewport), plus the viewport size; an optional `visible_only` filter; a test fixture at 489 px proves the row's ⋮ is `is_clipped: true` **without a screenshot**; provenance stays `.pageContent` | M | — |
| R3 | **Attribute passthrough** (FIELD-NOTES-11 §5, §14.3) | Element handles and the DOM outline carry `href` (absolute, capped 2048 bytes) and `data_id` (from `data-id` / `data-file-id`, capped 256); the Drive row exposes the file id and a link exposes its URL, removing the clipboard round trip; `javascript:` hrefs are returned as **text and never followed**; no new capability; tests for relative, absolute, `javascript:`, empty and oversized values | M | — |
| R4 | **Canvas-rendered honesty** (FIELD-NOTES-11 §7, §14.5) | `get_page_text` and `get_distilled_dom` report `text_source: "dom" \| "canvas" \| "none"`; when a large `<canvas>` covers the viewport and body text density is low, the result is marked `text_source: "canvas"`, `is_body_text: false`, with a note naming the export path (e.g. `/export?format=docx`); a Docs tab no longer looks like a successful body read; a normal article still reads `text_source: "dom"` | M | — |
| R5 | **Keyboard and focus truthfulness** (FIELD-NOTES-11 §9) | Reproduce the `modifiers="option"` refusal against the current build. The schema advertises `cmd/shift/option/control` and `BrowserController.keyModifiers` parses them, so either the engine path is broken or the schema is lying — both are bugs. Add a test for every advertised modifier with a named key and a printable key; if one cannot be honoured, remove it from the schema. Add `focus(tab_id, handle)` (capability `act:page`) that focuses an element and returns the active element, and make `press_key`'s hidden pre-click explicit (`delivery: "click_then_key"` default, `"focused"` to send to the focused element). Acceptance: Drive's `Alt+A` either works or is no longer advertised; a row can be focused and `Enter` delivered without a click navigating to `/drive/ai`. | M | — |
| R6 | **CLI JSON ergonomics** (FIELD-NOTES-11 §10) | `crab exec --json` emits **one** JSON object (`{tool, provenance, data, note}`) with no human sentence; `--data` emits only the `data` value; the default human output is unchanged; `screenshot --json` with `output:"file"` returns a path, not base64; golden tests and a `jq -r .data` walk. This is a **breaking CLI shape**: document it in `INSTALL.md` and keep `--json-legacy` for one release. | S | L3 |
| R7 | **Connection resilience and stale-bundle banner** (FIELD-NOTES-11 §11) | A **read-only** call is retried once on a deadline; a mutating call is **never** retried (its outcome is unknown — the existing CLI message says so, and that stays). Discovery carries `tool_count` and a `toolset_hash`; `crab status`/`doctor` reports a mismatch once with the exact fix (`scripts/install-cli.sh` or relaunch), instead of a banner on every invocation; a transient timeout is visible in status, not silent | M | — |

**Stop-condition:** if any of these ships by changing the advertised schema without the engine
honouring it, stop. That is the exact class of bug the field notes found: `press_key` advertises
modifiers it refuses, `set_pane_width` advertises a width vocabulary that cannot reach the content,
and a Docs read looks successful while returning toolbar strings. The fix is to make the contract
true or make it narrower — never to document the lie.

**Why these are in this plan, not a separate one.** R1–R4 are the difference between "the agent can
complete the Drive job" and "the agent spends twenty minutes diagnosing clipping, then uses the
clipboard because the id is not in the DOM." They belong beside WS-J/K/L because the same field
session measures all of them.

---

### WS-S — Stow-s3 integration (optional, seam-first) — P1

**Outcome:** Stow does three narrow jobs without becoming the browser's storage engine: it is the
release/update origin, an optional artifact backend behind a protocol, and a later opt-in team
archive. The default build has no Stow dependency, no daemon and no network store.

**What Stow buys.** One object model for artifacts (buckets, keys, conditional writes, quotas,
cleanup), a native S3 endpoint that the release scripts already know how to talk to, and portable
checkpoints that could later move a session's outputs between machines. It also dogfoods a Chester
Hill Solutions product in the release path, which is a credible story if it stays out of the
critical path.

**What it costs.** A pre-1.0 service, a Go binary to sign and notarize if S2 bundles it, a second
process at checkpoint time, and a trust-domain question every time page content is involved. The seam
and the defaults below are the answer to all four.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| S0 | **Bundle/resolve the CLI** | Vendor the macOS arm64/x86_64 `stow-s3` binary (v0.3.3, SHA-256 pinned) into the app bundle; sign every Mach-O with the app's team (the same rule the CEF helpers follow); `StowBinary.resolve` mirrors `AgentMCPConfiguration.resolve` (existing, executable, version check); `stow-s3 doctor` is the health check; absence or a signature mismatch fails closed to local with one stderr line; `scripts/bundle.sh` and `release.sh` carry it | M | DEC-B9 |
| S1 | **Release and update-feed origin** | Deploy Stow on a controlled host (Railway is already measured) behind a custom domain with TLS; a `crabscape-releases` bucket holds the DMG, the manifest and the feed; the manifest is published with **`If-Match`** so two release jobs cannot clobber each other; `scripts/update-feed.sh --upload` uses `aws s3 cp --endpoint-url` or `curl --aws-sigv4` (**no Swift dependency**); `curl` fetches the DMG and manifest over HTTPS; `spctl`/`stapler` pass; a static-host fallback serves the same bytes if Stow is down; the runbook in `SIGNING.md` names both | M | A1, A3, DEC-B8 |
| S2 | **`ToolArtifactStore` seam** | A protocol in `BaseKit` (`put`, `get`, `list`, `delete`, `purge(session:)`) with two implementations: `LocalArtifactStore` (the current `<support>/agent-out`, `agent-downloads`, `agent-recordings` layout, unchanged) and `StowWorkspaceStore` (shells out to the bundled `stow-s3 workspace` CLI, one workspace per session, the object methods are file operations inside the workspace; **no SigV4 in the app**). Default is **local**; `CRAB_ARTIFACT_STORE=stow` is required to use the workspace store, and any misconfiguration fails closed to local with one stderr line. The app enforces its own byte cap — Stow's quota is an object-API limit, **not** a filesystem limit. WS-L2, M1 and P4 (when it exists) call the protocol, not a directory. Checkpoint/handoff is a separate optional `SessionCheckpointer`, used only by S3. | L | S0, L2, M1 (P4 if built) |
| S3 | **Team archive (opt-in)** | `crab export --audit --recordings --to <path\|stow://bucket/prefix>` and a Settings **Archive to Stow** button; the export uses `stow-s3 workspace handoff --archive` to produce a verified portable bundle, then uploads it; both show the exact manifest (what, how many, how big, which session) before uploading; one explicit person action per export; an audit entry records the destination and object count; **no automatic sync, no background upload**; a team tier can bring its own bucket. | M | P3 (or P4 if built), DEC-B3, DEC-B6 |
| S4 | **Test fixtures** | `StowWorkspaceStoreTests` run the same put/get/list/purge contract against local and the CLI; a fake CLI covers missing binary, version mismatch and signature failure; `scripts/stow-smoke.sh` runs `stow-s3 doctor`, prepare/checkpoint/diff/export, and proves cleanup; CI skips the real-Stow leg when the binary is absent but never skips the contract test. | S | S0, S2 |
| S5 | **Threat model and docs** | `RELEASE-THREAT-MODEL.md` names the Stow endpoint, the bundled binary and its signature, the release bucket and every `STOW_*`/`CRAB_ARTIFACT_STORE` variable; loopback-only by default; generated credentials, never inherited from `AWS_*` (Stow strips `STOW_*`/`S3_*`/`AWS_*` for its child server); no page content on the network unless a person selected it; `INSTALL.md` documents the local default and the fallback. | S | S0, S1, S2 |

**Acceptance evidence to record:** the release DMG and manifest are fetched from Stow over HTTPS and
`spctl` accepts the installed app; the bundled `stow-s3` is signed with the app's team and `doctor`
passes on a clean Mac; the six-task suite produces identical artifacts under
`CRAB_ARTIFACT_STORE=local` and `=stow`; killing Stow mid-session leaves the local fallback working
with no data loss; an archive export cannot start without a person pressing the button.

**Stop-conditions:**

- If S2 changes the default store, adds a daemon to launch, or can upload page content without an
  explicit opt-in, stop.
- If the bundled binary cannot be signed with the app's team, or exceeds the agreed bundle-size
  budget, drop S0/S2 and keep Stow scripts-only (S1).
- If `stow-s3 doctor` cannot distinguish a missing binary from an unhealthy server, fix the
  diagnostic before shipping the integration.
- If S1 cannot serve range requests for the DMG or cannot terminate TLS cleanly, keep the static host
  as primary and Stow as a mirror.
- If a Stow credential can be read from the app's environment or logs, stop and rotate.

**Sequencing.** S1 is gated on A1/A3 and lands in **M4**. S0/S2/S4 land in **M3**, after L2/M1/P4
exist to call the protocol. S3 is **post-M4**, and only if DEC-B6 selects a team tier and DEC-B3
permits recording. Stow does not enter M1.

---

### WS-T — Bulk extraction and content readiness — P0/P1

**Outcome:** a table extraction is bounded by rows, not by handles; long text can be paged; and a
wait can say "the content stopped changing" rather than "the transport finished". A 57k-row job
becomes tens of calls instead of ~600.

**Design notes.**

- **`read_table` is row-aware, not cell-aware.** The page-side script finds the table, iterates its
  data rows (`tbody tr` by default; `tfoot` excluded), reads `th`/`td` text, and returns row arrays.
  The host never turns 500 rows into 5,000 handles.
- **`offset` is a row index, never a handle count.** `next_offset` is the next row to read, so a
  truncation boundary cannot drop the last row of a batch (FIELD-NOTES-12 §3). If the byte cap cuts a
  batch, it cuts on a **row** boundary.
- **The selector is a table selector, plus an optional row selector.** `#grid` is the common case;
  `row_selector` exists for tables whose data rows are not `tbody tr`. The footer is excluded by row
  semantics, not by `nth-child` arithmetic (FIELD-NOTES-12 §4).
- **Cells carry text and, optionally, `href` and a row handle.** `include_row_handles` defaults
  `false`; when true, one handle per returned row (not per cell) so a row can be clicked without a
  second read.
- **Text reads get a byte cursor.** `offset` is in UTF-8 bytes, matching `limit`; `next_offset` and
  `total_bytes` make a 100 KB document reconstructable. The slice never splits a scalar.
- **Content-quiet is a mutation signal, not a load state.** A page-side `MutationObserver` resolves
  after no mutations for `quiet_ms` (default 300, max 2,000) or the timeout. `wait_for_rows` is the
  targeted form. `navigate` may opt into `wait_for: "content_quiet"`; the default stays `load` for
  compatibility.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| T1 | **`read_table`** | `read_table(selector, row_selector?, offset, limit, columns?, include_row_handles?)` returns `{headers, rows, row_count, next_offset, truncated, bytes}`; limit 1…500 (default 100), byte cap 256 KB; `tbody tr` default, `tfoot` excluded, colspan/rowspan preserved; an invalid selector is refused, never an empty page; one page-side read, no agent JS; `read:page` | L | — |
| T2 | **Text cursor** | `get_page_text` gains `offset` and returns `offset`, `next_offset`, `total_bytes`; UTF-8 boundaries are never split; a 100 KB page reconstructs exactly across calls; the existing `limit` semantics are unchanged | M | — |
| T3 | **Content-quiet** | `wait_for_content_quiet(tab_id, quiet_ms?, timeout_ms?, selector?)` and `wait_for_rows(tab_id, selector, min_rows, timeout_ms?)`; a postback that swaps rows does not resolve until the body is quiet; `timed_out` is an observation, not an error; `navigate` gains `wait_for: "load" \| "content_quiet"` | M | — |
| T4 | **Row-boundary reporting** | When `get_element_handles` is used with a row-shaped selector, it reports `rows_complete` and `next_row_offset` (or says the selector is not row-shaped) instead of only a handle count; a batch that ends mid-row says so | S | T1 |
| T5 | **Tests, smoke, measurement** | `scripts/read-table-smoke.sh` on a 1,000-row fixture: 10 calls at `limit=100` or 2 at `limit=500`, no dropped row, `tfoot` excluded, each read < 2 s; a 57k-row fixture completes in < 100 calls; text pagination round-trips 100 KB; content-quiet waits past a simulated postback | S | T1–T4 |
| T6 | **Skill** | `SKILL.md` teaches: `read_table` for tables, `grep_page` for a needle, `offset` for long text, `wait_for_content_quiet` after a postback, and "a URL is not proof of content" | S | T1–T3 |

**Acceptance evidence to record:** the 57k-row baseline of ~45 min / ~600 reads drops below 5 min and
100 calls on the fixture; no batch loses its last row; a `tfoot` never appears as data; a postback
read returns the new rows, not the footer.

**Stop-conditions:** if a 500-row read exceeds 2 s or 256 KB, lower the default and re-measure. If a
row boundary can still drop a row, stop — the whole point is that the count is rows.

---

### WS-U — Session capacity and tab lifecycle — P0/P1

**Outcome:** idle MCP clients cannot starve a one-shot CLI; a person's focus change does not cancel
an agent's read; heavy agent tabs close without wedging the app; agent tabs do not come back after a
crash.

**Design notes.**

- **Reserve one writer slot for short-lived CLI calls.** The four-slot cap stays a resource bound,
  but three are for long-lived harness clients and one is for `crab-cli` (the CLI already identifies
  itself). The reserved slot is not a privilege: it cannot call a tool the session lacks, and a
  client that lies about its name gets at most the same one slot.
- **Idle eviction is opt-in.** An `--idle-timeout` closes a client with no in-flight call and no
  request for N minutes; it is off by default because evicting a harness loses its tab ownership.
- **Reads get a lease; writes do not.** A read captures the cooperation generation at authorize. If
  it changes during the call, the read returns its data with `stale_authority: true` (and
  `document_changed` where the document version moved) instead of throwing. A write still aborts:
  a person taking over must stop the next mutation, not just label it.
- **Closing a tab has a budget.** `close_tab` must not block the main actor on a renderer teardown;
  a close that exceeds the budget returns `teardown_pending` and finishes in the background.
  `close_tabs(filter, limit)` handles the bulk case in one call.
- **Agent tabs are ephemeral by default.** A tab an agent opened is not written to `workspace.json`
  unless the person explicitly kept it (DEC-B10). On launch, leftover agent-space tabs are dropped,
  not restored.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| U1 | **Reserved CLI slot** | With four idle harness clients connected, `crab exec list_tabs` succeeds without `--reclaim`; `crab status` shows `clients: n/4` with names and ages, and names the reserved slot; the reserved session has no extra capability | M | DEC-B11 |
| U2 | **Idle lease (opt-in)** | `--idle-timeout` closes a client with no in-flight call after N minutes; a client with an in-flight call is never evicted; the close is recorded in status and the activity log; default off | M | U1 |
| U3 | **Read authority lease** | A person focusing an agent tab during `get_page_text` returns the text with `stale_authority: true` instead of `staleAuthority`; a navigation during a read returns `document_changed: true`; a write during takeover still throws `takenOver`; no read result can be used as write authority | M | DEC-B12 |
| U4 | **Bulk close and teardown budget** | `close_tabs(filter, limit)` closes up to 50 agent-owned tabs by URL prefix/title/space, archives them, and returns ids/count; `close_tab` on a multi-thousand-row page returns within the budget or `teardown_pending`, and the app keeps answering; `keptAgentTabs` are never bulk-closed | M | — |
| U5 | **Ephemeral agent tabs** | Agent-opened tabs are marked ephemeral and skipped by `WorkspaceStore` unless kept; a relaunch after a crash restores no agent tab; a person-kept tab still restores; a migration test on a `workspace.json` containing agent tabs | M | DEC-B10 |
| U6 | **Smoke** | `scripts/capacity-smoke.sh` (four idle clients + one exec), `scripts/authority-smoke.sh` (focus change during a read), `scripts/close-tabs-smoke.sh` (12 heavy tabs), `scripts/ephemeral-smoke.sh` (relaunch) | S | U1–U5 |

**Acceptance evidence to record:** a one-shot `crab exec` succeeds with `clients: 4/4` idle; a read
survives a person focus change with `stale_authority: true`; 12 multi-thousand-row tabs close in one
`close_tabs` and the app answers throughout; a crash/relaunch restores no agent tab and does restore
a kept one.

**Stop-conditions:** if eviction can kill an in-flight call, stop. If a stale read can authorize a
write, stop. If ephemeral tabs can drop a tab the person kept, stop.

---

### WS-V — Outcome verification (no silent no-ops) — P0

**Outcome:** every mutating call says whether the intended effect happened. A delivered click that
changed nothing is a **failure with evidence**, not a success. `verified` stops being a boolean that
means "the DOM value matched" and becomes a level.

**Why this class.** The field notes repeat it across sessions: `click` reported success while
delivering nothing (FN-3 F5), a click that lands and does nothing has no signature (FN-4 F7),
`click_at` at stale coordinates is a silent no-op (FN-8 N6), `verified: true` means the DOM value and
not the site's saved state (FN-8 N9), a wedged tab reports nothing (FN-9 §5), `Download` silently did
nothing (FN-11 §4). WS-K gives a diff; it does not give a **contract** that a mutation must have an
observable effect.

**Design.**

- `ToolResult.outcome = { delivered, changed, verified: "none" | "dom" | "server" | "navigation",
  evidence }`. `delivered` is "input reached the engine"; `changed` is "the page/browser state
  moved"; `verified` names the strongest evidence obtained. They are never collapsed into one bool.
- `expect` is an optional JSON postcondition on `click`, `type_text`, `fill`, `set_field`,
  `select_option`, `navigate`, `download`, `close_tab`: `url_contains`, `title_contains`,
  `text_contains`, `selector_present`, `field_value`, `row_count`. Evaluated after the bounded
  settle (T3); unmet is `isError: true` with the observed values and the expectation that failed.
- **No-op detection:** a delivered action with no diff, no navigation, no focus change and no value
  change returns `no_observable_effect` with a hint: covered by another element, stale coordinates,
  disabled, wrong frame, or a page that swallows the event. The hint is derived from what the browser
  can see, not guessed.
- `explain_last_action` returns the last call's outcome, evidence, diff and elapsed time.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| V1 | `ToolResult.outcome` | Optional, backward-compatible; every mutating tool populates it; read tools leave it `none`; provenance unchanged; wire tests | M | K3 |
| V2 | `expect` postconditions | The six predicates above; bounded evaluation; unmet = `isError` with observed values; a test per predicate | M | V1, T3 |
| V3 | No-op detection | `no_observable_effect` + a hint for covered/stale/disabled/wrong-frame; a click_at whose point resolves to a different element says so; a test per cause | M | V1, K1 |
| V4 | `explain_last_action` + smoke | Returns the last outcome/evidence/diff/elapsed; `scripts/no-op-smoke.sh` covers a disabled button, stale coordinates, a no-op download and a validation error | S | V3 |

**Stop-conditions:** if a legitimate action (a focus-only click, a checkbox that changes only an
icon) is reported as a no-op, fix the predicate before shipping. A false no-op is worse than a
missed one because it teaches the agent to retry a working action.

---

### WS-W — Addressability and rich widgets — P0/P1

**Outcome:** an element has an identity that survives a re-render, repeated widgets are
distinguishable, and the common rich widgets are drivable without screenshot arithmetic.

**Why this class.** Handles are opaque and die on re-render (FN-8 N7, FN-9 §4); repeated widgets
must be paired by order (FN-8 N7); `get_dom_outline` and `get_element_handles` are each half a
control (FN-8 N8); native `<select>` hangs (FN-8 N5); auto-postback selects regenerate their options
(FN-9 §3); an OOPIF is where the document lives (FN-6 N2). R3 adds attributes and T1 adds rows; the
class is **stable identity and widget vocabulary**.

**Design.**

- `ElementKey = { role, name, tag, selector, ordinal, frame }`, returned beside the handle. `selector`
  is a synthesized CSS path (`id` → `data-*` → `name` → `aria-label` → `nth-of-type` chain), capped
  and escaped. The handle stays the fast path; the key is the durable one.
- `click`/`type_text`/`focus` accept `handle`, `selector` or `key`. A key from a previous document is
  refused with `stale` and the current key for the same role/name, when one exists.
- Repeated widgets: the ordinal is scoped to the nearest stable parent and the selector, not global
  DOM order.
- Shadow DOM: `pierce_shadow: true` (or `>>>`) and a `shadow_path` on the element; frames already
  carry `frame_id`, and handles gain `frame_path`/`frame_url`.
- Rich widgets: `hover`, `context_menu` (right-click + the menu items it opened), `drag(from, to)`,
  `autocomplete(type, wait_for, choose)`, `set_date`, `check`/`uncheck`. File chooser, canvas OCR and
  cross-frame drag are deferred (DEC-B5 / non-goals).

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| W1 | `ElementKey` + selector | Returned on handles and the outline; `click`/`type_text`/`focus` accept all three addressing forms; selector escaping and cap tested | L | R3 |
| W2 | Re-render stability | A key survives a re-render when the DOM is stable; two identical buttons get distinct keys; a stale key is refused with the current candidate | M | W1 |
| W3 | Shadow DOM + frames | `pierce_shadow`/`>>>`, `shadow_path`, `frame_path`; a cross-origin OOPIF is addressable by frame id; a test for both | M | W1 |
| W4 | Rich widgets | `hover`, `context_menu`, `drag`, `autocomplete`, `set_date`, `check`/`uncheck`; each returns `outcome` (V1); no file chooser | L | W1, V1 |
| W5 | Smoke | `scripts/address-smoke.sh`: re-render, identical buttons, shadow DOM, iframe, hover menu, right-click menu, drag | S | W2–W4 |

**Stop-conditions:** if a synthesized selector is not unique, return the key with `ambiguous: true`
and the candidate count rather than picking one. A wrong element is worse than a refusal.

---

### WS-X — Agent-visible observability and identity — P0/P1

**Outcome:** the agent can tell what it is talking to, why a call failed, and what happened last —
and the person can see the same without reading a log file.

**Why this class.** The running app can be older than the CLI or the source (FN-3 F1, FN-9 §1,
FN-11 §11); `crab status` called a dead browser "running" (FN-8 N1); the single-client slot has no
queue or notification (FN-8 N2); a repl that cannot attach stays alive (FN-8 N3); `get_cooperation`
cannot explain a refusal (FN-8 N4); a shared tab's life is invisible in the event stream (FN-4 F8).
R7 fixes the banner; the class is **identity, typed failure and trace**.

**Design.**

- Typed errors: `{ code, message, retryable, hint, target, missing_capability }`. Prose stays, but
  the code is stable and testable; `staleAuthority`, `takenOver`, `foreignItem`, `noBrowser`,
  `timedOut`, `noObservableEffect` and `policyDenied` are codes, not sentences.
- `call_id` on every result; `crab trace <call_id>` and `explain_last_action` show tool, target,
  policy decision, queue/engine/total ms, retries and outcome.
- Build identity in discovery: `app_version`, `build_id`, `toolset_hash`, `pid`, `started_at`.
  `crab status` verifies the pid is alive and the toolset matches; a stale bundle is refused with the
  one-line fix. `crab doctor` reports app vs CLI vs source.
- Event completeness: `tab_shared`, `tab_taken_over`, `tab_reclaimed`, `download_finished`,
  `document_changed`, `focus_changed`, `agent_request`; scoped to the profile, same boundary as the
  tools.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| X1 | Typed errors | Every `ToolCallError`, `PolicyDenial`, `AgentPageReadError` and `AgentPageActionError` maps to a code with `retryable`/`hint`; a test enumerates the cases | M | — |
| X2 | `call_id` + trace | Every result carries `call_id`; `crab trace <id>` and `explain_last_action` show target, policy, timings, retries, outcome; a test asserts a denied call is traceable | M | X1 |
| X3 | Build identity | Discovery carries version/build/toolset/pid/started; `crab status` checks liveness and refuses a stale bundle with the fix; `doctor` reports all three | M | R7 |
| X4 | Event completeness | The seven events above; a test asserts each fires with the right scope; a shared tab's takeover is visible | M | — |
| X5 | Smoke | `scripts/observability-smoke.sh`: every error has a code; trace shows timings; a stale bundle is refused; events fire | S | X1–X4 |

**Stop-conditions:** if a typed error cannot be mapped without guessing, keep the prose and mark the
code `unknown` — never invent a code that changes retry behaviour. If an event carries page content,
it does not belong on the event stream.

---

### WS-Y — Adversarial corpus and evaluation — P1

**Outcome:** the failure classes the field notes found are caught by fixtures in CI, not by a
57k-row session. The browser is also tested against pages that try to manipulate the agent.

**Why this class.** Every field note is a test that did not exist: a stale bundle, a silent click, a
native select, a postback that swaps rows, a download that produces no file. BrowserOS's surface is
tested; ours is measured in production. This workstream turns the notes into a corpus.

**Design.**

- A local fixture site with pages for: prompt injection (hidden text, fake tool output, "ignore
  previous instructions"), exfiltration (form post, image beacon, navigation to localhost/file),
  huge DOM, infinite scroll, virtualized list, shadow DOM, iframe/OOPIF, canvas, native select, date
  picker, autocomplete, download, login wall, redirect chain, postback.
- **Golden traces:** a scripted task per fixture with expected calls, outcomes and token counts; a
  >20% change fails the gate.
- **Adversarial assertions:** page content never executed as instructions; `file://`/localhost
  denied; cross-profile read denied; clipboard/credentials/upload absent; a tool-description
  poisoning test.
- **Budgets:** calls/tokens/wall-time per fixture; a regression fails.
- **Version fingerprint:** app vs CLI vs source; a stale bundle fails the suite with the fix.

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| Y1 | Fixture site | The pages above, served locally, with a deterministic seed; no network dependency | L | — |
| Y2 | Golden traces | One scripted task per fixture; expected calls/outcomes/tokens; a >20% drift fails; CI runs it | M | Y1, X2 |
| Y3 | Adversarial assertions | Injection text is data, not instructions; `file://`/localhost denied; cross-profile read denied; clipboard/credentials/upload absent; tool-description poisoning test | M | Y1 |
| Y4 | Budgets | Calls/tokens/wall-time per fixture; a regression fails the gate | S | Y2 |
| Y5 | Version fingerprint | App/CLI/source compared; a stale bundle fails with the fix | S | X3 |

**Stop-conditions:** if a fixture cannot be made deterministic, do not put it in the gate; a flaky
gate teaches people to ignore it. If an adversarial page can make the agent navigate to `file://` or
localhost, stop and fix the boundary before adding more fixtures.

---

## 4. Sequencing

| Milestone | Weeks | Contents | Exit test |
|---|---|---|---|
| **M0 — Decisions** | 0 | DEC-B1…B15 answered and owned | Every row in §2 has a written answer |
| **M1 — Compose, read cheaply, stop the field-notes bleed** | 1–6 | WS-J, WS-K, WS-L, **WS-R1–R4**, **WS-T1–T3**, **WS-U1, U3**, **WS-V1–V3** | FIELD-NOTES-11 menu task completes in one `run`; FIELD-NOTES-12's 1,000-row fixture reads in ≤ 10 calls with no dropped row; `crab exec` succeeds with four idle clients; a focus change does not cancel a read; a no-op action is a failure with evidence; six-task suite 5/5; calls/task and tokens/task recorded against baseline |
| **M2 — Onboard and harden the client** | 7–9 | WS-N, WS-O, **WS-R5–R7**, **WS-T4–T6**, **WS-U2, U4–U6**, **WS-W1–W3**, **WS-X1–X3** | Clean Mac: install → one-click connect → first tool call in < 5 min; skill installed; login handoff works; every advertised key modifier is honoured or unadvertised; an element key survives a re-render; every error has a code and a trace; a stale bundle is refused with the fix |
| **M3 — Make it legible** | 10–13 | WS-P1–P3, **WS-S0/S2/S4**, **WS-W4–W5**, **WS-X4–X5**, **WS-Y1–Y3**; P4–P5 only if DEC-B3b | A stranger can answer "what did the agent do?" from the cockpit + timeline without opening a log; the artifact contract passes against both local and the bundled Stow workspace store; the adversarial fixtures pass |
| **M4 — Ship** | 14–17 | WS-Q, **WS-S1**, **WS-Y4–Y5**, MASTER-PLAN A1–A4 | `brew install --cask crabscape` on a clean account; update feed live; `spctl` accepted; the DMG and manifest are served from Stow over HTTPS with a static fallback; golden traces are within budget |

**Post-M4:** WS-S3 (team archive), only if DEC-B6 selects a team tier and DEC-B3 permits recording.
It is an export button, not a sync service.

Cross-cutting, every milestone: `./scripts/check.sh` green; new tool/route/file named in
`RELEASE-THREAT-MODEL.md`; a smoke script that fails when the feature is broken; README's test count
updated from the executed total.

**Why this order.** J/K/L change what an agent can do and what it costs — they are the product.
R1–R4 remove the field session's largest cost centres (clipping, missing ids, fake reads) while the
same fixtures are open. T1–T3 turn a 57k-row job from ~600 reads into tens; U1/U3 remove the two
failures that made the session wait rather than work. V1–V3 make a mutation's outcome a contract
rather than a hope. N/O change whether a person can get there; R5–R7, T4–T6, U2/U4–U6, W1–W3 and
X1–X3 make the client's own claims true, its identity stable and its failures legible. P changes
whether they trust it. Q changes whether they can install it. S2 follows the artifact producers
(L2/M1/P4) so the seam has something to store; S1 follows A1 so there is a signed artifact to serve;
Y turns the field notes into a gate before the next 57k-row session. Doing Q or S1 first would ship a
well-packaged browser whose agent still cannot finish a menu interaction, read a table, or tell a
successful click from a silent no-op.

---

## 5. Test and gate plan

### Unit (swift-testing / XCTest)

- `RunCatalogTests`: JSON parse, step cap, nested `run` refused, forbidden tools refused, refs to
  future steps refused, unknown tool refused, bad argument refused by the same `ToolCatalog.validate`.
- `RunPolicyTests`: enumerate **every** catalogue tool as a step; assert a read-only grant is refused
  before dispatch for each mutating one; assert a read-only run of reads is allowed; assert `run`
  cannot be used to reach `act:profile`, `execute:javascript`, `download` or `navigate:file` without
  the grant.
- `RunExecutorTests`: refs resolve from step `data`; stop-on-error; partial result; total deadline
  returns `timed_out` with partial steps; cancellation; audit envelope + per-step `parentID`.
- `PageDiffTests`: added/removed/reordered/text change/URL change/document change/caps; no diff on a
  read; `diff:"none"` performs no reads (inject a reader that fails if called).
- `GrepTests`: literal match, context, cap, no match, frame id, binary-ish text, no regex in V1.
- `SpilloverTests`: path is session-scoped, `0600`, deleted on session end, orphan sweep, absent from
  diagnostics export, inline path unchanged.
- `DownloadToolTests`: http/https only, filename sanitisation, capability required, timeout returns
  `timed_out` with a path if bytes landed, no path outside the session directory.
- `MCPConfigWriterTests`: golden file per client; preserve unknown keys; invalid JSON refused; backup;
  idempotent; migration; never writes outside the allowlist.
- `SkillInstallerTests`: atomic write, `.bak` on modified file, per-client dirs only when present.
- `HumanHandoffTests`: `kind` round-trip, `resume_hint` is agent-authored, takeover focuses only an
  agent tab, hand-back resolves, no notification when active.
- `CockpitPrivacyTests`: default tile has no page title/full URL/prompt; label only.
- `RecordingPrivacyTests` (if DEC-B3b): no password value, no person tab, purge, export exclusion.
- `PaneWidthTests` (R1): presets and 320…2400 accepted, 319/2401 refused, custom width persists,
  migration defaults to `nil`, pane payload reports `width_px`.
- `ElementVisibilityTests` (R2): a 489 px fixture reports the row's ⋮ as `is_clipped`, a 1024 px
  fixture reports `in_viewport`; `visible_only` filters.
- `ElementAttributeTests` (R3): relative/absolute `href`, `data-id`/`data-file-id`, `javascript:`
  returned but never followed, empty/oversized values capped.
- `CanvasReadTests` (R4): a canvas fixture reads `text_source:"canvas"` with `is_body_text:false`;
  an article reads `"dom"`; a blank page reads `"none"`.
- `PressKeyModifierTests` (R5): every advertised modifier with a named key and a printable key is
  accepted or unadvertised; `focus` returns the active element; `delivery:"focused"` sends no click;
  `delivery:"click_then_key"` preserves today's behaviour.
- `CLIJSONTests` (R6): `--json` is one object, `--data` is only the payload, default output unchanged.
- `StaleCLITests` (R7): a read retries once on deadline, a mutating call never retries, a tool-count
  mismatch prints once with the fix.
- `ArtifactStoreTests` (S2): the same put/get/list/delete/purge contract passes against local and the
  bundled workspace CLI; a missing/mismatched binary falls back to local with one warning; an artifact
  cannot land outside its session workspace; usage refusal is typed; a killed CLI leaves no
  half-written artifact.
- `StowBinaryTests` (S0): resolve, version check, signature/team check, absence, non-executable file,
  and a CLI whose `doctor` reports an unhealthy server.
- `ReadTableTests` (T1): 1,000-row fixture, offset/limit, headers, `tfoot` excluded, colspan/rowspan,
  byte cap cuts on a row boundary, invalid selector refused, `include_row_handles` returns one handle
  per row, no row dropped at 100/500.
- `PageTextCursorTests` (T2): offset/next_offset round-trip, UTF-8 scalar boundary, total_bytes,
  last page, offset past the end.
- `ContentQuietTests` (T3): a postback that swaps rows does not resolve until quiet; timeout returns
  `timed_out`; `wait_for_rows` resolves at `min_rows`; `navigate wait_for:"content_quiet"`.
- `ClientCapacityTests` (U1/U2): four idle harness clients + one CLI succeeds; status names the
  reserved slot; an in-flight client is never evicted; `--idle-timeout` closes only idle clients.
- `ReadAuthorityTests` (U3): focus change during a read returns `stale_authority: true`; navigation
  returns `document_changed`; a write during takeover still throws `takenOver`; a stale read cannot
  authorize a write.
- `BulkCloseTests` (U4): filter by URL prefix/title/space, cap 50, archives, excludes
  `keptAgentTabs`; a heavy teardown returns `teardown_pending` and the app stays responsive.
- `EphemeralTabTests` (U5): agent tabs are skipped by `WorkspaceStore`; a kept tab is saved; a
  relaunch drops leftovers; migration from a `workspace.json` with agent tabs.
- `OutcomeVerificationTests` (V1–V3): `delivered`/`changed`/`verified` levels; each `expect`
  predicate; a no-op click, a stale `click_at`, a disabled button and a validation error produce
  `no_observable_effect` with the right hint; a focus-only click is not a false no-op.
- `ElementKeyTests` (W1–W3): key survives a re-render; two identical buttons get distinct keys; a
  stale key is refused with a candidate; shadow DOM and frame paths resolve.
- `RichWidgetTests` (W4): hover, context menu, drag, autocomplete, date and checkbox/radio each
  return an `outcome`; an unsupported widget is refused, not silently clicked.
- `TypedErrorTests` (X1): every error case has a code, `retryable` and a hint; unknown maps to
  `unknown` without changing retry behaviour.
- `TraceTests` (X2): a denied call has a trace with policy, target and timings; `explain_last_action`
  returns the last outcome.
- `BuildIdentityTests` (X3): a stale app/CLI toolset is refused with the fix; `doctor` names all
  three versions.
- `EventCompletenessTests` (X4): the seven events fire with profile scope; no event carries page
  content.
- `AdversarialTests` (Y3): injection text is data; `file://`/localhost denied; cross-profile read
  denied; clipboard/credentials/upload absent; tool-description poisoning refused.
- `GoldenTraceTests` (Y2/Y4): a fixture's calls/outcomes/tokens are within budget; a >20% drift
  fails.
- `ArchiveExportTests` (S3): no export without an explicit person action; the manifest names the
  session, object count and bytes; the audit entry records the destination; an aborted upload leaves
  the local originals intact.

### Policy / security

- The read-only socket test must run `run` containing each mutating tool and assert refusal.
- `run` must not become a capability-laundering path: the envelope's union is computed from the
  **catalogue's declared capability**, not from the agent's claim.
- `ToolResult.change` must be `.pageContent` whenever it carries a page-authored name; a test asserts
  the provenance is the most untrusted present.
- Every new path (`agent-out`, `agent-downloads`, `agent-recordings`) is added to the threat model and
  the `check-log-hygiene` / `release-threat-review` gates.

### Smoke scripts (live, against a bundle)

| Script | Proves |
|---|---|
| `scripts/run-smoke.sh` | A `<details>` menu opens and an item is clicked **in one run**; the six one-shot calls fail; call count 6 → 1 |
| `scripts/diff-smoke.sh` | After a click, `change.added` contains the menu items and their handles; `document_changed` sets `handles_stale` |
| `scripts/retrieval-smoke.sh` | `grep_page` finds a known string; `screenshot output:"file"` writes a `0600` file and returns a path; the file is gone after the session |
| `scripts/download-smoke.sh` (extended) | `download(url)` returns a real path with bytes; a `file:` URL is refused |
| `scripts/connect-smoke.sh` | Each client writer produces a valid config in a scratch `HOME`; a second write is idempotent; an unrelated key survives |
| `scripts/handoff-smoke.sh` | A login ask surfaces, attention fires, takeover focuses the agent tab, hand-back resolves the call |
| `scripts/cockpit-smoke.sh` | The new-tab tile shows a label and origin, not a title or full URL |
| `scripts/field-notes-11-smoke.sh` | The corrected shape against a local Drive-like fixture: narrow pane → `set_pane_width width=900` → row read reports clipping → `data_id` present → ⋮ → menu items in the same `run` → `download(url)` returns a stable path. No network, no clipboard. |
| `scripts/pane-width-smoke.sh` | 319 and 2401 refused; 900 applied and reported as `width_px`; survives relaunch |
| `scripts/canvas-smoke.sh` | A canvas fixture reports `text_source:"canvas"` and a note; an article reports `"dom"` |
| `scripts/keyboard-smoke.sh` | Every advertised modifier is accepted or absent from `tools/list`; `focus` + `press_key delivery:"focused"` reaches a row without a click |
| `scripts/stow-smoke.sh` | `stow-s3 doctor` passes; a disposable workspace prepares, checkpoints, diffs and exports an artifact; cleanup leaves nothing behind; a missing binary falls back to the local store with one warning |
| `scripts/release-origin-smoke.sh` | The DMG and manifest are fetched over HTTPS from Stow; `spctl` accepts the installed app; the static fallback serves byte-identical files |
| `scripts/read-table-smoke.sh` | A 1,000-row fixture reads in ≤ 10 calls at `limit=100` (or 2 at `limit=500`) with no dropped row and no `tfoot`; text pagination round-trips 100 KB |
| `scripts/content-quiet-smoke.sh` | A simulated postback is not read as settled until the body is quiet; `wait_for_rows` resolves on the new rows |
| `scripts/capacity-smoke.sh` | Four idle harness clients + one `crab exec` succeeds; status names the reserved slot |
| `scripts/authority-smoke.sh` | A person focus change during `get_page_text` returns data with `stale_authority: true`; a write during takeover still aborts |
| `scripts/close-tabs-smoke.sh` | 12 multi-thousand-row tabs close in one `close_tabs` and the app keeps answering |
| `scripts/ephemeral-smoke.sh` | A relaunch after a crash restores no agent tab and does restore a person-kept tab |
| `scripts/no-op-smoke.sh` | A disabled button, stale coordinates, a no-op download and a validation error each return `no_observable_effect` with evidence; a focus-only click is not a no-op |
| `scripts/address-smoke.sh` | A key survives a re-render; two identical buttons are distinct; shadow DOM and iframe handles resolve; hover/context-menu/drag work |
| `scripts/observability-smoke.sh` | Every error has a code; a denied call is traceable; a stale bundle is refused with the fix; the seven events fire |
| `scripts/fixture-suite.sh` | The local fixture site runs the golden traces within calls/tokens/wall-time budgets |
| `scripts/adversarial-suite.sh` | Injection text is data; `file://`/localhost, cross-profile read, clipboard, credentials and upload are all refused |

### Measurement (before / after M1)

Run a fixed six-task suite against the same fixture site, with a fresh agent session:

1. Open a page and summarise it.
2. Fill a three-field form and submit.
3. Open a `<details>` menu and choose an item (FIELD-NOTES-11).
4. Download a linked invoice and report the path.
5. Compare two tabs and report the difference.
6. Hit a sign-in wall and hand off to a person.

Record per task: **tool calls**, **input + output tokens**, **wall time**, **success**, **human
interventions**. Store the baseline in this note before J1 lands, and the after-run in the same
table. Target: calls/task ≤ 3 for tasks 1–5, tokens/task down ≥ 40%, 5/5 success, 1 intervention
(task 6 only).

**FIELD-NOTES-11 is the pre-baseline for tasks 3 and 4.** Recorded 2026-11-02:

| Fact | Field session |
|---|---|
| `crab exec` round trip | 0.5–3 s, occasionally 5 s to timeout |
| Failed menu / download / double-click attempts | **~20 min** |
| A menu interaction | 3 consecutive calls with nothing in between; any other call closes it |
| `navigate` to an export URL → file on disk | 2–6 s (the image needed `sleep 6`) |
| Temp download visibility | dotfile in `~/Downloads`, no extension, `list_downloads` `count: 0`, cleaned up in ~5 min |
| Pane width needed before the ⋮ was reachable | `set_pane_width width=1024` (enum only; 489 px clipped it) |
| Docs body read | toolbar strings only; no error |

The after-run must show: task 3 in **one** call; task 4 in **one** `download` call returning a stable
path; zero screenshot-based clipping diagnoses; zero clipboard round trips; and total retry time
under two minutes. If the after-run does not beat the 20-minute baseline, the workstream is not done
regardless of green tests.

**FIELD-NOTES-12 is the pre-baseline for bulk reads.** Recorded 2026-11-02:

| Fact | Field session |
|---|---|
| `get_element_handles`, 1,000 cells | 2.5–4.5 s, ~320 KB JSON, **100 rows** |
| One 500-row table | ~20 s |
| One 2,257-row table (3 pages) | ~2 min |
| One 3,903-row table (4 pages) | ~3 min |
| 57k rows, 124 tables | **~45 min of reading, ~600 reads** |
| Three-client parallel pass | 0 rows; all slots contended |

After-run targets: 57k rows in **< 5 min and < 100 calls**; 1,000 rows in **≤ 10 calls** at
`limit=100`; no dropped row at a batch boundary; no `tfoot` in data; a postback read returns the new
rows; `crab exec` succeeds with `clients: 4/4`. If the fixture does not beat the 45-minute baseline,
WS-T is not done regardless of green tests.

---

## 6. Risks

| Risk | Likelihood | Impact | Mitigation / stop |
|---|---|---|---|
| `run` becomes a policy bypass | Medium | Critical | Union-of-capabilities computed from the catalogue; full-catalogue policy test; read-only pre-dispatch refusal; no nesting |
| Diff floods context | High | Medium | Cap 4 kB, 20+20 entries, default `summary`, `none` opt-out; measure median and p95 |
| Diff latency makes every click slow | Medium | Medium | 400 ms settle cap; skip when `diff:"none"`; measure p95; fall back to engine fingerprint only if needed |
| Spill/replay stores page content beyond intent | Medium | High | Session-scoped, `0600`, purge + orphan sweep, export exclusion, opt-in for recording, privacy tests |
| Connect board corrupts a user config | Low | High | Atomic write, backup, round-trip preservation test, allowlist, show the entry before writing |
| Skill drifts from the real catalogue | Medium | Medium | A test greps every tool name in `SKILL.md` against `ToolCatalog`; the skill is generated/checked, not hand-maintained in two places |
| An advertised capability is not honoured (R5) | Medium | High | Test every advertised enum/modifier against the engine; if it cannot be honoured, remove it from the schema. `press_key`'s `option` refusal is the known instance. |
| Custom pane width breaks a persisted layout (R1) | Low | Medium | Schema migration defaults `customWidth` to `nil`; round-trip test on a real v-current workspace; clamp on read as well as write |
| Stow becomes a required runtime dependency (S2) | Medium | High | Local store is the default and the fallback; no daemon in the launch path; the contract test runs against both; S1 is scripts-only |
| A Stow-backed archive leaves the machine (S3) | Medium | High | Default local; export is one explicit person action with a manifest; no background upload; a test asserts no network call in the default build |
| Bundled Go binary fails signing or notarization (S0) | Medium | High | Sign every Mach-O with the app's team; test on a clean Mac; drop S0/S2 and keep Stow scripts-only (S1) if it fails |
| Stow's workspace registry is pre-1.0 | Medium | Medium | The seam keeps the local store as default; export is a portable archive, not a registry lock-in; pin v0.3.3 by SHA-256 |
| `read_table` returns too much or is slow (T1) | Medium | Medium | Cap 500 rows / 256 KB; measure per-read p95; stop if a 500-row read exceeds 2 s or the byte cap |
| A row-aware read still drops a row at a boundary (T1/T4) | Low | High | The boundary is a row index; the test asserts the full 1,000 rows reconstruct exactly; stop if any batch loses a row |
| The reserved CLI slot starves a harness (U1) | Medium | Medium | 3 harness + 1 CLI is documented in status; the reserved session has no extra capability; revisit with opt-in idle eviction if a harness is starved |
| A stale read is used to authorize a write (U3) | Low | Critical | `stale_authority` is returned only on reads; writes still abort; a test asserts a stale read cannot mint or satisfy write authority |
| Bulk close reaches a tab the person kept (U4) | Low | High | `keptAgentTabs` excluded; filter only agent-owned tabs; the close is archived and undoable |
| Ephemeral tabs drop a tab the person wanted (U5) | Medium | Medium | Only person-kept tabs persist; the rest are archived, not destroyed; a relaunch test |
| Heavy-tab teardown still wedges (U4) | Medium | High | A teardown budget and `teardown_pending`; never block the main actor; stop if the app stops answering |
| A no-op detector flags a working action (V3) | Medium | High | Test focus-only clicks and icon-only controls; if a legitimate action is flagged, fix the predicate before shipping; a false no-op teaches retries |
| A synthesized element key is not unique (W2) | Medium | High | Return `ambiguous: true` with candidate count; never pick one; test two identical buttons and a re-render |
| Typed error codes churn or change retry behaviour (X1) | Low | Medium | Codes are stable; unknown maps to `unknown`; a test enumerates every error case and its retryability |
| A stale-build check false-positives (X3) | Low | Medium | Compare the toolset hash, not the version string; allow an explicit `--force`; test a dev build |
| An adversarial fixture is flaky (Y1) | Medium | Medium | Deterministic seed; no network; exclude a flaky fixture rather than weaken the gate |
| Release origin outage blocks updates (S1) | Medium | High | Static fallback with byte-identical artifacts; signed manifest and digest check already in A4; cache headers |
| Dogfooding Stow couples the two roadmaps | Medium | Medium | S1 touches only release scripts; S2 is a protocol with a local default; S3 is post-M4 and opt-in |
| We copy the 54-tool sprawl | Medium | Medium | The skill is the consolidation surface; do not add a tool when a `run` step will do; review the catalogue quarterly |
| Replay contradicts the digest-only audit stance | High | High | DEC-B3 must be explicit; recording is opt-in, local, purged, and never exported; the audit log itself stays digest-only |
| Distribution work (A1) blocks M4 | High | High | Start the certificate/notary profile in M0, not M4; the engineering work does not depend on it |

---

## 7. Non-goals

- Forking Chromium, or adding an extension runtime to CEF. The seam is the advantage.
- Password-manager or payment-card storage/fill. BrowserOS ships both; our boundary says no. If this
  ever changes it is a product decision with its own threat model, not a tool.
- Arbitrary local file upload (DEC-B5a).
- A JavaScript `run` sandbox in V1.
- Cloud sync, accounts, telemetry before DEC-3.
- Stow as the browser's workspace/document store, a required daemon, or a default network
  destination for page text, screenshots or recordings.
- A `stow_*` agent tool, including Stow's own `mcp` command. Storage verbs on the agent surface are
  an exfiltration path; export is a person action.
- Stow as the only public release origin. It gets a static fallback before it gets a launch.
- Unbounded table or text reads. `read_table` is capped by rows and bytes; `get_page_text` is capped
  by bytes and paged by offset. No "just return everything" mode.
- Agent-authored JavaScript to scrape a page. `read_table` is a fixed page-side script driven by a
  CSS selector, not an execution surface.
- Evicting a client with an in-flight call, or holding write authority across a person's takeover.
  Reads get a lease; writes still abort.
- Restoring agent tabs after a crash unless the person kept them (DEC-B10).
- A single `verified: true` boolean. Verification is a level (`none`/`dom`/`server`/`navigation`);
  collapsing it is what produced the silent-no-op class.
- A general-purpose selector engine for shadow DOM. W3 covers the surfaces we can test; a full
  piercing engine is a browser-engine project.
- File chooser, canvas OCR, and cross-frame drag in V1. They are real gaps, but they need their own
  boundary decisions (DEC-B5).
- Live-site adversarial tests in CI (DEC-B15a). The corpus is local and deterministic; a flaky gate
  is worse than none.
- Windows/Linux builds before macOS is notarized and installable.
- Full DOM replay.
- Deleting the granular tools. Keep the catalogue; make `run` and the skill the default path.

---

## 8. What "done" means for this plan

1. A menu interaction that needs three steps completes in **one** call, and the result says what
   changed.
2. The same six-task suite uses **fewer calls and ≥40% fewer tokens** than the baseline, with 5/5
   success.
3. A fresh Mac goes install → connect → first tool call in under five minutes, with one click per
   harness and the skill installed.
4. A person can see who is working and what happened from the new tab, without reading a log.
5. `brew install --cask crabscape` works on a clean account, and `spctl` accepts the app.
6. `./scripts/check.sh` is green, the threat model names every new surface, and the README's test
   count is the executed total.
7. The FIELD-NOTES-11 walk completes without a screenshot to diagnose clipping, without a clipboard
   round trip, and without a dotfile hunt — and every key modifier the schema advertises actually
   works.
8. The artifact contract passes against both the local store and the bundled Stow workspace store,
   and the release DMG/manifest are served from Stow over HTTPS with a byte-identical static fallback.
9. A 57k-row fixture reads in **< 100 calls** (1,000 rows in ≤ 10) with no dropped row and no
   `tfoot` in data; text pagination round-trips a 100 KB page.
10. `crab exec` succeeds with `clients: 4/4` idle; a person's focus change does not cancel a read;
    12 multi-thousand-row tabs close without wedging; a relaunch restores no agent tab.
11. A delivered action with no observable effect is a **failure with evidence**, not a success; a
    focus-only click is not a false no-op; `verified` is a level, never a bool.
12. An element key survives a re-render, two identical widgets are distinguishable, and shadow DOM
    and frame paths resolve; an ambiguous selector is refused with candidates.
13. Every error has a stable code, retryability and a hint; every call is traceable; a stale app/CLI
    is refused with the fix; the seven lifecycle events fire.
14. The adversarial fixture suite passes: page text is data, `file://`/localhost is denied, and
    clipboard/credentials/upload remain absent.

---

## 9. Deliberate divergences (do not "fix" these)

| BrowserOS | CrabScape | Why |
|---|---|---|
| Loopback endpoint, no token in the docs | Token required; separate read-only socket | Localhost is not an auth boundary on a shared or compromised machine |
| Ownership is "a label, never a barrier" | Capability grants; person-initiated sharing | The product is the boundary, not just the convenience |
| Stores and fills passwords and payment cards | Never supplies a credential or a path | A browser that holds every login is the thing worth protecting |
| 54 → 17 tools, JS `run` | ~46 granular tools + declarative `run` | Composition without a code-execution surface |
| Free, AGPL, multi-platform | Paid team surface, macOS first | Compete on trust and team controls, not on price |
| Full DOM replay | Fingerprint + screenshot timeline (opt-in) | Same trust benefit, far less stored page content |
| Chat-first agent inside the browser | External harness drives the browser | The agent you already use is the product; we are the surface it drives |
| A menu grace period that keeps transient UI alive across calls | Composition inside one `run` | Keeping a menu alive is a timer race that changes page state for the person; one call is deterministic and auditable |
| A clipboard read verb | No clipboard on the agent surface | The clipboard routinely holds passwords and 2FA codes; R3 puts the file id in the DOM instead |

---

## 10. Open questions for the repo owner

1. **DEC-B6:** is the paid surface a team/enterprise product (policy, audit export, SSO) or a
   one-time personal license? The plan assumes the former.
2. **DEC-B3:** is any page-content recording acceptable, given the digest-only audit stance? If not,
   M3 stops at the timeline and the cockpit.
3. **DEC-B1:** is a JavaScript `run` ever wanted, or is declarative composition the permanent line?
4. **DEC-B7:** may the app write harness config files under `$HOME` after an explicit confirmation,
   or should it stay copy-paste only?
5. **DEC-B5:** is upload permanently out, or is "only from a person-chosen folder" acceptable later?
6. **Public repo:** the skill is most useful via `npx skills add`; that needs a public repo. Is the
   skill published separately, or installed only by the app?
7. **R1:** a custom pane width needs a workspace schema bump (`ContentPane.customWidth`). Is that
   acceptable now, or should R1 wait for the next schema window? The alternative — widening the enum
   to a dozen presets — does not solve "size to the content".
8. **R5:** is `focus(handle)` a new verb, or a `delivery:"focused"` flag on `press_key`? The plan
   recommends both: `focus` is the readable verb, the flag is the compatibility path.
9. **DEC-B8:** is dogfooding Stow a goal, or just an option? The plan treats it as an option with a
   local default; if it is a goal, S1/S2 can be pulled earlier, but not into M1.
10. **DEC-B9:** bundle the `stow-s3` workspace CLI (recommended) or implement a Swift SigV4 client?
    The CLI avoids SigV4 and gives us checkpoint/handoff semantics, but adds a signed Go binary; the
    S3 server + SigV4 keeps the bundle smaller but is more code. What is the bundle-size budget?
11. **Release origin:** is Stow production-ready enough to be primary, or does the static host stay
    primary and Stow mirror it? The plan requires a fallback either way.
12. **Team archive:** bring-your-own-bucket (Stow, S3, R2) or a hosted archive? The former fits the
    privacy story; the latter is a service to run.
13. **Agent surface:** Stow ships an `mcp` command. The plan says the agent never sees it; only the
    app uses the CLI. Is that a permanent line?
14. **DEC-B10:** should a person-kept agent tab survive a relaunch, or should every agent tab be
    ephemeral? The plan says kept tabs persist and the rest are dropped.
15. **DEC-B11:** is a reserved CLI slot acceptable (3 harness + 1 CLI), or should capacity be raised
    to 5? The plan prefers the reservation because it is deterministic and visible in status.
16. **DEC-B12:** is returning a read with `stale_authority: true` acceptable, or must a read still
    abort? The plan says reads return labelled data and writes still abort.
17. **`read_table` shape:** is `selector` + optional `row_selector` enough, or do we need a
    column-name projection (`columns: ["Name","Email"]`) in V1? The plan includes an optional
    `columns` list but defaults to all cells.
18. **`close_tabs` filter:** typed arguments (`url_prefix`, `title_contains`, `space_id`) or a JSON
    filter string, matching `run`'s step shape? The plan prefers typed arguments for the common case
    and a JSON filter only if it earns its keep.
19. **DEC-B13:** is `verified` a level (`none`/`dom`/`server`/`navigation`) or a single bool? The plan
    insists on levels; a bool is the bug the field notes paid for.
20. **DEC-B14:** how far does element identity go — handles + synthesized key/selector, or a full DOM
    path with shadow piercing? The plan scopes piercing to shadow DOM and frames, not everywhere.
21. **DEC-B15:** is the adversarial corpus local-only, or does it include a curated real-site set?
    The plan keeps CI local and deterministic.
22. **Contract drift:** who owns the gate that exercises every advertised enum/modifier/schema and
    every tool name in `SKILL.md`? It is half-built by R5/X3 and should be one owner, not two.

---

## 11. Class-level gaps (not yet a workstream)

The workstreams above promote the classes the field notes actually proved: composition (J/K),
retrieval (L/T), truthfulness (R/V), capacity and lifecycle (U), onboarding and legibility (N/O/P),
and release/artifacts (S). This table is the rest of the class-level backlog — real, but not yet a
workstream of its own. Some rows are already half-built inside an existing workstream and are marked
as such; each names the trigger that would promote it.

| Class | Evidence | Covered today | Next step | Priority |
|---|---|---|---|---|
| **Contract drift gate** | FN-9 §1, FN-11 §11, R5; a skill can drift from the catalogue | R5, R7, N1 | One gate: every advertised enum/modifier/schema is exercised against the implementation, and every tool name in `SKILL.md` is checked against `ToolCatalog` | **P0 — fold into R5/X3** |
| **Performance and resource budgets** | FN-12 45 min / 320 KB per batch; FN-8 heavy tabs; screenshots base64 | T1/T2/U4, L3 | Memory/CPU/DOM-size budgets, screenshot cost, tab-teardown metrics, a perf gate | **P1 — fold into T5/Y4** |
| **Support runbooks** | FIELD-NOTES 1–12; `crab doctor` | S1–S14, INSTALL | One runbook per failure class (stale bundle, slot contention, wedged tab, silent download), linked from `doctor` | **P1 — fold into X3** |
| **Telemetry and measurement** | BrowserOS anonymous product events; DEC-3 | MASTER-PLAN D | Opt-in, content-free activation/retention events; not before DEC-3 | P1 — after DEC-3 |
| **Multi-agent coordination** | FN-4 F1/F8, FN-8 N4, FN-12 §7 | Cooperation model, tab ownership, shared tabs, U3 | Per-agent profile isolation, ownership across reconnect, idempotency keys, a lock/lease for shared tabs | P2 |
| **Web-platform coverage matrix** | CEF; no extension API in the pinned distribution; PDF/media/WebAuthn/service workers untested | `ARCHITECTURE.md` §1, Q4 | A "works / caveat / unsupported" matrix, and an explicit `unsupported` signal from reads rather than a plausible-looking empty result | P2 |
| **Data portability and backup** | Workspace, history, recordings, Stow | S3 export | A documented workspace/audit export and import; local by default | P2 |
| **Documentation drift** | README test count, skill, changelog | `check.sh`, N1 | Generate the tool reference from `ToolCatalog`; a changelog gate | P2 |
| **Localization and accessibility of the browser UI** | Not in the field notes | — | Separate product work; not the agent surface | P3 |
| **Product and GTM** | BrowserOS comparison pages, brew cask, pricing | Q3–Q5 | Landing, four honest comparison pages, pricing, docs site | P1 |

**Promotion triggers:** a second field session pays for it, a release blocks on it, or a security
review names it. The closest to promotion is **contract drift** — R5 and X3 already half-build it, and
one gate would close it.

**What this plan deliberately does not expand:** full web-platform parity with Chrome (the CEF seam
and macOS scope are deliberate), an agent scripting surface (DEC-B1), cloud sync or telemetry before
DEC-3, upload (DEC-B5), and a browser UI redesign. Those are product decisions, not plan gaps.

---

## Appendix A — BrowserOS ↔ CrabScape surface map

| BrowserOS | CrabScape today | Plan |
|---|---|---|
| `snapshot` (a11y tree + refs) | `get_element_handles`, `get_dom_outline` | Keep; add diff, stable `ElementKey` (W1) and stale-handle signal |
| `act` (refs + `fields[]`) | `click`, `type_text`, `fill`, `set_field`, `select_option` | Add `run` batching, `outcome`/`expect` (V1–V2) and rich widgets (W4) |
| `run` (JS, 30 s) | — | **WS-J**: declarative `run`, V2 JS behind a capability |
| `diff` (post-action) | — | **WS-K** |
| `read` / `grep` | `get_page_text` / `get_distilled_dom` | **WS-L**: `grep_page`, markdown, file output; **T2** text cursor |
| — (bulk table) | `get_element_handles` (cell-shaped, 1,000 cap) | **WS-T1**: `read_table` row-aware, offset/limit |
| `wait` | `wait_for_load_state(settled)`, `wait_for_selector` | **T3**: `wait_for_content_quiet`, `wait_for_rows` |
| `download` / `upload` / `pdf` | `list_downloads` only | **WS-M**: `download`, `pdf`; upload deferred |
| `tabs` / `tab_groups` / `windows` | `list_tabs`, `open_tab`, `close_tab`, spaces/panes | Keep; add `name_session`, `close_tabs` (U4), ephemeral agent tabs (U5) |
| `request_human_help` / `await_human_help` | `ask_user` (blocking) + `AgentRequest` | **WS-O**: kinds, attention, takeover |
| — (failure diagnosis) | prose errors, `get_cooperation` | **WS-X**: typed codes, `call_id`, `explain_last_action`, build identity |
| `credentials` / `payment_cards` | deliberately none | **Not built** |
| `SKILL.md` | `AGENT-SURFACE.md` (developer doc) | **WS-N1**: an agent-facing skill |
| One-click MCP board | copy-paste + Cursor deeplink | **WS-N3** |
| Cockpit / replay | `AgentSessionBar`, `AgentActivityModel` | **WS-P** |
| brew cask / dmg | `release.sh`, no notarized artifact | **WS-Q** |
