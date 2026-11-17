# Orchestration plan — agent surface, run as a gated pipeline

> **Authority update (2026-11-18):** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. This is a historical proposal; its slices and IDs are contract/evidence references, not a queue.

Status: **proposal, 2026-11-02.** Supersedes the *scheduling* half of
[`engineering-breakdown.md`](engineering-breakdown.md); that note's slice catalogue (IDs, demos,
done-when) stays authoritative and is reused verbatim. Source plan:
[`browseros-learnings.md`](browseros-learnings.md) (WS-J … WS-Y).

Pattern: **gated wave pipeline**. Sequential waves; each wave is a parallel fan-out; each wave ends
in a hard gate whose artifacts are the only input to the next wave. No wave starts on a red gate.

**Execution specs for the first two waves are written:**
[`w0-w1-execution-spec.md`](w0-w1-execution-spec.md) — file-level, with citations, ready to dispatch
except `E1`, which still needs one recon pass.

---

## 1. Mission

**Intent:** ship the agent surface described in the breakdown as a sequence of demoable vertical
slices, executed by sub-agents, with a hard gate between waves.

**Why:** the breakdown has ~60 well-sliced tickets but a calendar-shaped sprint plan. Calendar
planning does not tell an orchestrator *what may run at once* or *what must not*. A pipeline makes
the dependency spine, the serialization points and the gate explicit, so work can fan out without
two agents corrupting `ToolCatalog.swift` in the same afternoon.

---

## 2. Key results

| # | Result | Measure |
|---|---|---|
| KR1 | A multi-step `run` opens a menu and clicks an item in **one** call | FIELD-NOTES-11 repro passes; six one-shot calls still fail |
| KR2 | Every action returns a bounded `change` + `outcome` + `call_id` | `click`, `type_text`, `fill`, `select_option`, `navigate` all carry all three |
| KR3 | No read returns more than its stated budget | 100 KB page readable in slices; 500-row table < 2 s / 256 KB; screenshot returns a path |
| KR4 | Every refusal is typed and actionable | 100% of error cases have a code; unknown → `unknown`; stale app/CLI refused with the fix |
| KR5 | `./scripts/check.sh` green at every wave boundary | 8 consecutive green gates; README test count matches executed total |

---

## 3. Assumptions (stated) and non-goals

**Assumptions**

- **A1.** The breakdown's slice catalogue is the source of truth for scope; this note only resequences
  it. IDs are stable across both documents.
- **A2.** Only two sub-agent types exist in this harness (`explore`, `general`). "Model tier" below is
  therefore *advisory effort guidance* passed via the model parameter, not a roster of distinct
  agents. This is a real constraint, not a detail — see §10 R6.
- **A3.** One engineer-equivalent (the orchestrator) holds the hot files and integrates; sub-agents
  propose patches against them rather than editing them concurrently.
- **A4.** Developer ID / notary profile is **not** available at wave 0 (the doc's Q4 is unresolved).
  J1 stays HITL and outside the pipeline.
- **A5.** "Done" means the breakdown's §7 definition of done, not "code compiles".

**Non-goals**

- Re-planning the product. WS-J…WS-Y are accepted as written.
- Calendar estimation. Waves are ordered by dependency, not by fortnight.
- Any new external dependency. CHS-first stands: **Stow-s3** for storage, a repo-local static file
  server (or `packages/http` / `scriptkit`) for fixtures.

---

## 4. Locked design decisions

The breakdown's §11 leaves five questions open. An orchestrator cannot fan out work behind an open
decision, so each is locked here with a default. Reversal is cheap now and expensive after wave 2.

| # | Question | **Locked choice** | Reversal cost |
|---|---|---|---|
| DEC-1 | Four engineers or three + release owner? | **Three execution lanes + human release owner.** Release (J) is HITL and is not an agent lane. | Low |
| DEC-2 | Two-week sprints or one foundations sprint? | **Neither — waves.** A wave is "one gate cycle", sized by dependency, not by calendar. | None |
| DEC-3 | Who owns the fixture site? | **The read lane (B) owns I1**, because C1/C3 and A1 all depend on it. No QA rotation. | Low |
| DEC-4 | Is the Developer ID available in wave 0? | **No.** J1 is HITL, blocked on the repo owner, tracked but never dispatched to a sub-agent. | Low |
| DEC-5 | Publish slices as GitHub issues now? | **No.** Keep in `.plan` until the team accepts granularity. | None |

Design forks found by reading the code — these would otherwise fork the implementation:

| # | Fork | **Locked choice** |
|---|---|---|
| DEC-6 | D1 says "custom width 320–2400", but `set_pane_width` takes `PaneWidthMode`, a **closed `String` enum persisted in the workspace file**. | **Additive, with a separate parameter.** Persist `ContentPane.customWidth: Double?` beside `widthMode` (WS-R1's field name); `decodeIfPresent`, `nil` = "use the preset". `set_pane_width` keeps `width` as the preset enum and gains a **separate `width_px` integer (320…2400)** — overloading `width` would make `"1024"` ambiguous between "the 1024 preset" and "a custom 1024". Add **one** effective accessor `ContentPane.viewportWidth = customWidth ?? widthMode.fixedWidth` and make `BrowserRootView.swift:319` use it. A `.custom` fifth enum case is **rejected**: the raw value is the persisted spelling, and it would still need the number beside it. **D1 is `large`.** |
| DEC-16 | Does a round-tripped `customWidth` require a workspace schema bump? | **Yes — `WorkspaceSchema.current` 6 → 7**, plus `case 6:` in `load()` and a `migrateV6`. `Workspace.swift:278` argues additive optionals need no bump, but `WorkspaceStore.swift:37-43` (the v3→v4 `share` precedent) is the one that applies: an older build would silently rewrite the file without the key. Leaving `current = 6` loses custom widths on the next `persist()`. |
| DEC-17 | Out-of-range `width_px`: clamp or refuse? | **Refuse.** `set_zoom` clamps, but it *deliberately advertises no maximum* (`ToolCatalogTests.swift:669-671`). `width_px` advertises `minimum: 320, maximum: 2400`, so a value outside it is a caller error the schema already promised to catch. The result always reports the value actually stored. |
| DEC-18 | Where do `change` and `outcome` live — top level of `ToolResult`, or inside `data`? | **Top level**, per WS-K ("add `change: PageChange?` to `ToolResult`"). `ToolResult` has four fields today (`ToolCatalog.swift:25-42`); both are optional, so old decoding is unaffected. Consequence: `ToolOutput.payload` prints only `data` (`ToolOutput.swift:14-19`), so the CLI needs a one-line summary or the fields are invisible to humans. `pageClick` is **shared with `press_key`** (`AgentSurfaceHost:1589`), and `click_at` uses a different payload with `.appState` provenance — all three are on the WS-K whitelist, so all three gain the fields together rather than `click` alone. |
| DEC-19 | Which catalogue array does `read_table` belong to — `readOnly` or `acting`? | **`acting`, with capability `read:page`.** `get_page_text` already sits in `acting` (`ToolCatalog.swift:217-226`) because `readOnly` is reserved for model-only reads; `read_table` is the same shape. This also fixes the two tests that encode the answer (`ToolCatalogTests.swift:374` count 41, `PolicyEngineTests.swift:555-585` exact set). |
| DEC-20 | Error-code spelling on the wire. | **`snake_case` on the wire, `camelCase` in Swift** — matching the existing wire convention (`width_mode`, `stale_authority`, `is_truncated`) and the Swift case names (`staleAuthority`). One mapping function, tested both ways. |
| DEC-21 | `document_changed`, the settle loop and the read cursor all need to know "did the page move?". Three mechanisms would be three chances to disagree. | **One page-side mutation generation.** `elementHelpersJS` installs a single `MutationObserver` (guarded, increments a counter only — no records, O(1) per batch) and every report carries `mutation_gen`. It serves: `document_changed` (gen moved), the settle loop (poll until gen is stable 2×50 ms / 400 ms), and the read cursor token (DEC-22). `documentVersion` is **not** used for this — it only moves on navigation start (`CefEngineTab.swift:801-805`). |
| DEC-22 | Read offsets into a mutable DOM. | **`next_offset` + the `mutation_gen` it was computed against.** A read whose token no longer matches is refused with the current offset and token, never silently shifted. `get_page_text` (C2) and `read_table` (C3/C4) share the token. |
| DEC-23 | `call_id` identity. | **Reuse the per-call activity UUID** already minted at `AgentSurfaceHost.swift:763`. Stamp it onto the returned `ToolResult` **in `call`, after `perform` returns** — `ToolResult` is a value, so no parameter needs threading through `AgentPageActing`, and the seam stays unchanged. The same id goes on the audit entry. |
| DEC-24 | D1 person-facing scope. | **Agent-only for now.** `width_px` on the tool; the toolbar and ⌘K cycle keep their four presets; cycling from a custom width advances to the next preset and clears `customWidth`. `CommandCatalog` help/keywords are **not** updated in this slice. |
| DEC-25 | **Resequencing:** FND-1 must not ship without the per-step capability check. `run` would otherwise be a privilege-escalation hole — a `read:sidebar` session could `run` a `navigate` step. The breakdown puts A2 (union policy) *after* A1, which is after FND-1. | **Fold the minimal union check into FND-1.** `run` maps to the **weakest** capability (`read:sidebar`) and every step's capability is checked at envelope time, before dispatch — so escalation is structurally impossible. **A2 becomes the exhaustive full-catalogue test** plus the read-only demo, not the first implementation. This satisfies the WS-J stop-condition at the first wave rather than the third. |
| DEC-26 | **Resequencing:** advertising a one-step-only `run` is a trap, but an unadvertised tool is uncallable (`call` requires membership in `ToolCatalog.all`, and `unimplemented` filters it out) — so FND-1 could not demo `crab run` at all. | **FND-1 implements the loop (1…50 steps) with no `$ref`.** A1 becomes `$ref` + the menu fixture + the six-calls-vs-one evidence. The loop is the loop; splitting it from the first step buys nothing and costs an unadvertisable slice. |
| DEC-27 | Smoke ownership, given `check.sh` runs none. | **The orchestrator runs each wave's smoke** against a built bundle and pastes the output into the ticket before the gate passes. CI is unchanged. New smokes are added to `local-smoke.sh:28` so the next person runs them too. |
| DEC-28 | E1: the writer cap (4) is enforced at **accept**, before the handshake (`AgentSurfaceHost.swift:577-581`), but the only signal that identifies a one-shot CLI call is `clientInfo.name`, which arrives at **`initialize`** (`:596`), after registration (`:627-641`). Kernel identity cannot help — `crab` is one binary for `exec`/`repl`/`tools`. | **Provisional accept + confirm at `initialize`.** The writer socket serves 4 harness slots **plus one provisional connection**. A 5th connection is accepted provisionally; at `initialize`, if its name is a one-shot verb (`crab exec`, `crab tools`) it is confirmed as the reserved slot (at most one); anything else — a repl, a harness, a lying name — is closed immediately, before it can call a tool. Stricter than DEC-B11's "a lying client gets at most the same one slot", and needs no new socket or protocol. Reservation accounting joins the existing `connectionLock` critical sections (`:573-581`, `:627-645`) so it cannot race `stdioAcceptEpoch` teardown. |
| DEC-29 | FN-14 §4: an `ng-click` menu item fires its handler **and** the browser's default action, which posts back and raises a blocking `alert`; only `triggerHandler('click')` avoids it. Should `click` gain a "fire handlers only" mode? | **No mode for now.** `click` stays a real event — trustworthy input is the surface's product promise, and a synthetic-handler click is a different verb with different semantics on every framework. The escape hatch is JS evaluation behind `execute:javascript`, a capability decision already made. Recorded so it is not quietly added as a boolean; revisit only with measured need from the F-track widget work. |
| DEC-30 | A1: how does one `run` step name a value produced by an earlier step (a handle, an id, a text field)? FND-1 deliberately refused any third key on a step (`ToolCatalog.swift:2177`) and the transport is scalar-only, so a step's arguments arrive as strings. | **A reserved string prefix: `"$ref:<stepIndex>/<path>"`.** The index is 0-based and must be a **strictly earlier** step — a forward or self reference is refused at validation, before any side effect, because a forward ref makes the run's order meaningless and a self ref is a cycle. `<path>` is slash-separated keys and array indices into that step's result `data` (`$ref:0/handles/0/handle`). The resolved value must be a **scalar** and is stringified; an object or array is refused, because an argument is a scalar and silently re-typing it is how a caller's model drifts from the contract. Shape and ordering are checked at validation; existence is checked at the step, so a bad path is an **in-band step failure** naming the ref — never a throw, which would collapse the run into one error blob and discard what it already did. `$$` at the start of a value escapes to a literal `$`, so a caller can send the characters `$ref:` as data. Provenance is unchanged: a value resolved from a page read is page content, and the run that contains that step is already page content. |
| DEC-7 | `run` could nest. | **`run` never nests.** `$ref` resolves server-side to a prior step's result; a nested `run` is refused with a typed error. |
| DEC-8 | `run` policy could be per-step. | **Union.** The whole run is refused before dispatch if any step exceeds the session's authority (that is A2's demo). |
| DEC-9 | Diff size and modes. | Per WS-K: `diff: "none" \| "summary" \| "full"`, default `summary`. Cap **20 added + 20 removed, 120 chars each, 4 kB total**, `truncated: true`. `diff:"none"` performs **zero** reads. Fingerprint = `agentPageElements` before/after, `maxHandles: 120`, boxes ignored; settle = unchanged for two consecutive 50 ms reads or 400 ms total, reported as `settled_ms`. |
| DEC-10 | `ElementKey` identity. | **`role + accessibleName + ordinal + DOM path hash`**, plus a synthesized CSS selector. `click` accepts handle **or** selector **or** key. |
| DEC-11 | Typed errors — replace or wrap? | **Wrap.** Existing `CustomStringConvertible` error enums gain `code` / `retryable` / `hint`; no enum is rewritten wholesale. |

| DEC-12 | Two ID spaces collide: the learnings note's `J1–J5` are **`run`** tasks, while the breakdown's `J1–J5` are **release** tasks. Same for `W1–W5` (address) vs breakdown `F`, `R1–R7` vs `D1–D7`, `X*` vs `G*`, `Y*` vs `I*`. | **The breakdown's IDs are the only dispatch IDs.** A sub-agent brief must never say "do J3". The mapping below is the translation table; learnings IDs are cited only as `WS-J/J3`. | — |

**ID translation (learnings → dispatch).** `run` = WS-J/J1–J5 → A1–A3 · diff = WS-K/K1–K5 → B1–B3 ·
retrieval = WS-L/L1–L4 → C1, C6 · controls = WS-R/R1–R7 → D1–D7 (1:1) · capacity = WS-U/U1–U6 →
E1–E5 · outcome = WS-V/V1–V4 → B1, B4–B6 · address = WS-W/W1–W5 → F1–F4 · observability =
WS-X/X1–X5 → G1–G4 · corpus = WS-Y/Y1–Y5 → I1–I4 · onboarding = WS-N/P → H1–H9 · release =
WS-S/Q → J1–J5.

| DEC-13 | `run` result shape, limits and deadline. | Per WS-J: result is `{ status: ok\|failed\|timed_out\|denied, steps: [{index, tool, ok, data, note, error}], elapsed_ms, failed_step?, change? }`. Max **50 steps**; nested `run`, forbidden step tools and refs to future steps are refused at validate. **A budget running out is an observation (`timed_out`), not an MCP error** — the rule `wait_for_navigation` already follows. CLI deadline is `min(125, timeout_ms/1000 + 5)`, not the 30 s default. Audit stores **no step arguments**, only `parentID` + per-step outcome. |

| DEC-14 | G1: where do `code`/`retryable`/`hint` live on the wire, given tool failures are `result` + `isError: true` with a stringified text blob (`MCPServer.swift:270-281`) and `MCPToolWire` emits no structured content? | **`structuredContent`** carries `{code, retryable, hint, target, missing_capability}`; `content[0].text` keeps the human prose; `isError: true` is unchanged. Existing clients that only read text are unaffected — that is the whole reason not to put the code in the text. Classification is derived once in `AgentSurfaceHost.outcome(for:)` (`:2375`), which already type-casts denied vs failed. **Do not** invent a new JSON-RPC error code: these are tool outcomes, not protocol failures. | Low |

| DEC-15 | I1a: how are fixtures served, and on what origin? | **`mktemp` dir + `python3 -m http.server --bind 127.0.0.1 <ephemeral port>`**, copied from `scripts/field-smoke.sh:60-70` (the repo's existing pattern in six smokes). **Loopback HTTP only** — `file://` is loadable by CEF but resolves to `navigate:file`, which sits in `verbsNeedingConfirmation` (`PolicyEngine.swift:139,247-262`), so no automated test can drive it. Reuse `hillclimb/fixture/` (`index.html` form, `notes.html` table) where it already fits; add `menu.html` + a generated 1 000-row `table.html`. No new dependency: `Package.swift` stays at two packages. |

Illustrative envelope (the contract every later wave codes against):

```json
{ "tool": "click", "provenance": "pageContent", "call_id": "01J…",
  "outcome": { "delivered": true, "changed": true, "verified": "dom", "evidence": "…" },
  "change": { "url_changed": false, "title_changed": false, "document_changed": false,
              "added": [ { "role": "menuitem", "name": "Export", "handle": "…" } ],
              "removed": [], "counts": { "added": 1, "removed": 0 },
              "truncated": false, "settled_ms": 120 },
  "data": "…" }
```

`outcome.verified` is a **level** (`none` / `dom` / `server` / `navigation`) per DEC-B13, never a bare
boolean, and `delivered` / `changed` are never collapsed into it.

---

## 5. Orchestration pattern

Gated wave pipeline with two standing serialization points.

```mermaid
flowchart TD
  W0[W0 Contracts<br/>FND-1 · FND-2 · G1 · I1a] --> G0{{Gate}}
  G0 --> W1[W1 Cheap reads<br/>C1 C2 C3 · D1 D2 · E1]
  W1 --> G1{{Gate}}
  G1 --> W2[W2 Compose + diff<br/>A1 B1 · C4 C5 C7 · D3 E3]
  W2 --> G2{{Gate}}
  G2 --> W3[W3 Postconditions<br/>A2 A3 B2 B3 B4 B5 · D4 D5 · E2 E4 E5 · F1]
  W3 --> G3{{Gate}}
  G3 --> W4[W4 Truthful action<br/>B6 C6 D6 D7 · F2 G2 · H6 H8 · I1b]
  W4 --> G4{{Gate}}
  G4 --> W5[W5 Address + observe<br/>F3 F4 · G3 G4 · H1 H7]
  W5 --> G5{{Gate}}
  G5 --> W6[W6 Onboarding + corpus<br/>H2 H3 H4 H5 H9 · I2 I3 I4]
  W6 --> G6{{Gate}}
  G6 --> W7[W7 Release<br/>J1* J2 J3 J4 J5]
  W7 --> G7{{Gate}}

  HOT[(ToolCatalog.swift<br/>single writer)]
  SEAM[(PolicyEngine · AuditLog<br/>SessionGrant · AgentSessions<br/>seam review)]
  HOT -.serializes.-> W1 & W2 & W3 & W4 & W5 & W6
  SEAM -.serializes.-> W0 & W2 & W3 & W4 & W5
```

\* J1 is HITL and is a *wait* state, not a dispatched row.

**Why waves and not the sprint table.** The sprint table in the breakdown puts I1 (fixtures) in
sprint 4, while A1 (sprint 1) and C3 (sprint 0) both demo against fixtures. Running that plan as
written means two lanes inventing private fixtures in wave 1 and throwing them away. This plan splits
I1: **I1a** (menu `<details>`, 1 000-row table, form) lands in W0; **I1b** (injection, exfiltration,
huge DOM, widgets) lands in W4.

---

## 6. Team and subtasks

| ID | Role | Subagent | Model tier | Owns backlog IDs |
|---|---|---|---|---|
| T1 | Runtime implementer | `general` | large | FND-1, FND-2, A1, A2, A3, B1–B6, G1–G4 |
| T2 | Read/address implementer | `general` | large | C1–C7, F1–F4, I1a, I1b |
| T3 | Trust/lifecycle implementer | `general` | mid | D1–D7, E1–E5 |
| T4 | Product/onboarding implementer | `general` | mid | H1–H9 |
| T5 | Explorer (recon per wave) | `explore` | fast | Wave entry recon, hot-file conflict scan |
| T6 | Verifier | `general` | mid | Gate runs, smoke execution, drift check |
| T7 | Corpus/release engineer | `general` | mid | I2–I4, J2–J5 |
| H1 | Release owner | *human* | — | J1 (HITL) |

**Escalation rule.** A `fast`/`mid` row that fails its gate **twice** is retried one tier up with a
narrower brief and a second reviewer from another lane. A `large` row that fails twice stops the wave
and returns to the orchestrator — it means a locked decision in §4 is wrong, not that the agent needs
more attempts.

---

## 7. Subtask briefs

**T1 / FND-1 — `run` executor.** Goal: the step loop, schema → host → CLI → audit → test. Files:
`ToolCatalog.swift`, `PolicyEngine.swift`, `AgentSurfaceHost.swift`, `CLIArguments.swift`,
`CrabCLI/main.swift`, `ToolCallDeadline.swift`. Constraint: 1…50 steps, **no `$ref`**; the per-step
capability union is checked **at envelope time** (DEC-25) — `run` maps to the weakest capability so
it can never escalate. Done when `crab run --steps '[…]'` opens a tab, the union test enumerates the
whole catalogue, and a read-only session is refused a run containing `navigate`. Depends on I1a.

**T2 / C3 — `read_table` 100 rows.** Goal: headers, `tfoot` excluded, row boundary. Files: CEF page
script, `AgentPageReading.swift`, `BrowserSnapshot.swift`. Constraint: row boundary must be honest —
a partial row is never returned as a whole row. Done when 1 000 rows read in 10 calls with no dropped
row. Depends on I1a.

**T3 / D1 — custom pane width.** Goal: continuous 320–2400 exposed as a separate `width_px`.
Files: `Window.swift`, `BrowserRootView.swift`, `BrowserController.swift`, `AgentTabObservation.swift`,
`AgentActionPerforming.swift`, `WindowRegistryAgentSeams.swift`, `ToolCatalog.swift`,
`AgentSurfaceHost.swift`, `BrowserSnapshot.swift`, `WorkspaceStore.swift`.

Constraint: **DEC-6/16/17** — additive `customWidth`, presets preserved, schema **6 → 7**, out-of-range
refused. Three traps the code makes easy to miss:

1. `PaneWidthMode.fixedWidth` (`Window.swift:28-35`) is the **only** input to rendering
   (`BrowserRootView.swift:319`). Additive means the three exhaustive switches are *not*
   compile-checked, so `fixedWidth` will silently ignore the override — a compile-clean, render-wrong
   failure. Add `viewportWidth` and use it in exactly one place.
2. There are **two independent gates** on the width argument — `ToolCatalog.validate`
   (`:1628-1643`) and `AgentSurfaceHost.swift:1827` (`PaneWidthMode(rawValue:)`). Widening one and not
   the other yields `unknownValue` for every value the first accepted.
3. Changing `agentSetPaneWidth`'s signature breaks **five fake performers**; and
   `AgentVerbSurfaceTests.swift:24-31` freezes `func agent…(` *names* into a `Set`, so an overload is
   invisible to that gate.

Done when 489 px clips the ⋮, 900 does not, a custom width survives relaunch, and a v6 workspace loads
with `customWidth == nil`. Depends on nothing. **Tier: large.**

**T4 / H1 — `SKILL.md` + tool-name gate.** Goal: a skill whose every tool name is checked against
`ToolCatalog`. Constraint: the gate must fail on a typo'd tool name. Done when an agent given only the
skill completes the menu and table tasks. Depends on A1, C3.

*Remaining rows follow the breakdown's per-slice briefs unchanged; the "Done when" column below is
the authoritative one.*

---

## 8. Individually enumerated backlog

Wave assignment respects every dependency in the breakdown's §3 spine. `‖` marks rows safe to fan out
concurrently **within** the wave.

### W0-0 — Baseline (blocking, added 2026-11-02)

Discovered when FND-1 first ran the gate: **`check.sh` fails at pristine HEAD (860bc06)** for two
reasons that predate all wave work. Nothing can gate until both land. Not in the original breakdown —
this is the decomposition being revised on new information, per the orchestrator rules.

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| BL-1 | Executor-isolation trap: `@MainActor` test suites assign `onLine` closures that `UnixSocketChannel` calls on its own queue; the updated toolchain's runtime now traps on it (silent SIGTRAP, all 13 crash reports name `PageSessionTransportTests.oneTransportServesTwoPages`; `PersonTurnTransportTests`/`WorkTransportTests` share the pattern) | T1 `general` | large | — | the whole `AgentSurfaceTests` target runs green; the callback contract is explicit (`@Sendable`) or the latent races are fixed and the ratchet is proposed |
| BL-2 | IDN host spelling: this toolchain's URL parser emits `b%c3%bccher.example` where the code and tests assume `b%C3%BCcher…`/`xn--bcher-kva.example`; 7 deterministic failures in `BlocklistHostTests` + `FilterListAdversarialTests`, **reproduced at pristine HEAD** | T3 `general` | mid | — | the three suites green; matching verified end-to-end before choosing test-fix vs normalisation-fix; the 4.3 s test explained |
| BL-3 | **Non-blocking follow-up** from BL-1: ratchet the last un-`@Sendable` callback seam. The repo already does this twice (`HTTPEventStream.onClose`, `AgentSurfaceHost.onStatusChange`); `UnixSocketChannel.onLine/onClose` cannot, because a `@Sendable`-typed property cannot witness a non-`@Sendable` settable protocol requirement. Exact call-site list (from BL-1's report): `MCPProtocol.swift:21-23` (requirement types) → `MCPServer.swift:92-100` (+ `MCPServer: Sendable`) → `LoopbackHTTPServer.swift:85-86` (`LineCapture`) → `CrabCLI/main.swift:87-88` (+ `MCPClient: @unchecked Sendable`, with a comment on `Pending`'s semaphore ordering) → `AgentSurfaceHost.swift:621-625` → test fakes `MCPProtocolTests.swift:19-20`, `PersonTurnTransportTests.swift:19-24`, `WorkPageTests.swift:8-9`. `CrabMCP/main.swift` is already `@Sendable`. | T1 `general` | mid | G0 green | the compiler rejects an actor-isolated `onLine` assignment; the trap class cannot return silently |

### Field-note triage — FIELD-NOTES-13 (2026-11-03)

`ceff185` landed mid-W1. Per §10's rule ("a new note repeats a class → add it to the plan, not a
one-off patch"), its findings map to rows as follows:

| Finding | Disposition |
|---|---|
| §1 — a wedged host reports `health: healthy` while every call times out; `crab status` reads only cached state | **Extends G3 (W5):** status must probe the surface, not report cached state as health — a cheap liveness call, not just a pid check |
| §2 — `crab repl` never flushes results on a pipe; the buffer drains only at exit | **FN13-2 — landed (`d8b0988`).** stdout is block-buffered when it is not a terminal; the three repl output sites now write and flush through one `CLIStdout` helper. Pinned by a test that does **not** close the stream before reading (closing flushes, which is what hid the bug), plus a control asserting an unflushed block-buffered stream really does hold the bytes back |
| §3 — ~4 kB PTY line cap silently truncates; `\n` cannot be escaped in a value | **FN13-3 — landed (`0e56032`).** `@file:<path>` values resolved at the edge, the backslash rule made precise (`\"`/`\\` only), and a trailing backslash refused as either undoubled or a cut-short line. The PTY raw-mode half belongs to the client driver, i.e. the skill, not the server |
| §4 — **every `crab exec` leaves a client registered** (`pid unknown`), slots fill, new calls time out | **Folded into E1, landed (`12047d6`)** — the reserved slot cannot work on top of a leak; E1's addendum characterised the real cause (one serial queue blocking on the main actor) as **FN13-7** |
| §5 — narrow pane puts controls at negative x; `set_pane_width width=1280` re-laid the page and fixed the click | **Field-validates D1, landed (`1f67dd7`)** — the custom width is exactly the workaround the note found by hand. The diagnosis half (`is_clipped`) → **D2** (round 2); the refusal naming "outside the viewport; widen the pane" → **B5** (W3) |
| §6 — a disabled control reports the same "covered at its centre" as an overlay | **B5 (W3)** — split `disabled` from `covered`; the note's `<label>` workaround is skill material, not surface |
| §1+§4 root cause (E1's characterisation) — **one serial queue serves both listeners and every channel** (`AgentSurfaceHost.swift:322`) and **blocks on the main actor** (`DispatchQueue.main.sync` at `sessionDidInitialize` :3161; `performAction` :3126). A wedged actor strands pending EOFs behind it, so dead connections persist as slot occupants *in memory and in the sidecar*, and pending accepts never run — new connections time out in the kernel backlog instead of being refused. `pid unknown` is the fingerprint of a peer already dead when its accept finally ran | **New row FN13-7** (W2, large, T1): un-wedge the surface queue from the main actor. G3's probe *detects* the wedge; this *prevents* the stranded-disconnect class. E1's containment: one-shot ghosts can now only ever hold the one reserved slot, and it is reclaimable |

### Field-note triage — FIELD-NOTES-14 (2026-11-03)

Four findings, and **two are the same wedge the user hit twice in one session**. Both urgent fixes
landed ahead of W1 round 2, because the note is the live driver's blocker, not a future row.

| Finding | Disposition |
|---|---|
| §1 — the handshake replays the **whole** `audit.jsonl`, decoding every line with a date formatter, before `initialize` can answer; at 19 203 entries / 5.2 MB it outruns the 30 s budget and every connect fails. The ring keeps only 2 000, so decoding 19 203 is pure waste | **FN14-1 — landed 2026-11-03.** Tail-read bounded by the ring size; off the handshake's critical path. `AuditLog.load` (`Sources/AgentSurface/AuditLog.swift`), called at `AgentSurfaceHost.swift:3193`. Preserves: absence ≠ corruption, torn-tail skip, damaged-line skip, newest-first, `limit` |
| §2 — a main-thread **status-item redraw loop** (`_updateReplicantsUnlessMenuIsTracking` → `_redrawReplicantSnapshot`) spins under connect/disconnect churn, and every tool call does `DispatchQueue.main.sync`, so all execution hangs. `crab status` stays "healthy" because it reads on-disk state | **Expands FN13-7.** The named mechanism is `AgentMenuBarExtra`'s `NSStatusItem` redraw per session event, blocking every `main.sync` in dispatch (`performAction` `:3126`, reads `:3098`, and FND-2's capture). FND-2 did **not** introduce the hop — it multiplies the hops per action (before-read + settle reads). FN13-7 now covers both: un-wedge dispatch **and** stop the per-session redraw |
| §3 — a full writer socket makes the CLI **abort** (`Abort trap: 6`, five `crab-*.ips`) instead of reporting the refusal; from a PTY it looks like the browser died | **FN14-2 — landed (`6c8c582`).** `fail()` (`main.swift:19`) and ten other sites used the **raising** `FileHandle.standardError.write`, which raises `NSException` on `EIO` when the pty is gone → SIGABRT. One non-raising writer (raw `write(2)`), every stderr site routed through it, refusal exits non-zero. More common now that the reserved-slot refusal is a normal state |
| §4 — a trusted `click` on an `ng-click` item fires the default action, posts back, and raises a blocking `alert`; `Runtime.enable`/`Page.navigate` then time out | **FN14-3** (W2) + **DEC-29**. Surface half: a click-triggered alert must surface via `get_dialog`/`handle_dialog` and must not read as "nothing moved". CDP half is **client-side** — `CDPAttachment.swift` is a detection snapshot, not a command path, so no browser-side auto-dismiss can exist; recorded for the skill. DEC-29 locks `click` as a real event, no suppress-default mode |

### W0 — Contracts



Status: **I1a and FND-1 have landed** (checkpoint `cbfc77d` + the alias fix `22be3c8` on branch `w0`).
Remaining order: **BL-1 ∥ BL-2 → FND-2 → G1 → gate G0**. The baseline rows land first because they
own `Tests/AgentSurfaceTests` and `Sources/BaseKit`, which FND-2 and G1 also touch.

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| FND-1 | `run` executor: 1…50 steps + per-step capability union | T1 `general` | large | I1a | `crab run` opens a tab; union test enumerates the whole catalogue; read-only refused a `navigate` step (**DEC-25/26**) |
| FND-2 | `change` + `outcome` + `call_id` on `click` | T1 `general` | large | — | click returns bounded diff, `verified` level, trace id |
| G1 | Typed errors with `retryable`/`hint` | T1 `general` | mid | — | **`ToolCallError`, `PolicyDenial`, `AgentPageReadError`, `AgentPageActionError` all map to a code with `retryable`/`hint`; a test enumerates every case of those four types** (39 cases). Unknown → `unknown` |
| I1a | Fixtures: `<details>` menu, 1 000-row table, form | T2 `general` | mid | — | three pages served over loopback HTTP on an ephemeral port; `file://` is **not** used (DEC-15) |

### W1 — Cheap reads (all ‖)

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| C1 | `grep_page` literal + file output | T2 `general` | mid | I1a | 100 KB searched without returning it; big match set → path |
| C2 | `get_page_text` offset/`next_offset` | T2 `general` | mid | I1a | 100 KB reconstructs exactly; no UTF-8 split; stale token refused (**DEC-22**) |
| C3 | `read_table` 100 rows | T2 `general` | large | I1a | 1 000 rows in 10 calls, no dropped row; boundary lands on a row start; `tfoot` excluded (**DEC-22**) |
| D1 | Custom pane width 320–2400 + `width_px` | T3 `general` | **large** | — | 489 clips ⋮, 900 does not, survives relaunch; v6 workspace loads with `customWidth == nil`; schema is 7 (**DEC-6/16/17/24**) |
| D2 | `in_viewport` / `is_clipped` on element reads | T3 `general` | mid | — | clipped ⋮ diagnosable without a screenshot |
| E1 | Reserved CLI slot + `clients: n/4` | T3 `general` | mid | — | `crab exec` succeeds with four idle clients; status names the reserved slot; a 5th repl is closed at `initialize` (**DEC-28**, spec W1-6) |

### W2 — Compose + diff

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| FN13-7 | Un-wedge the surface from the main actor: **both** blockers — (a) the per-channel serial queue that blocks on `main.sync` for accepts/disconnects (`AgentSurfaceHost.swift:322`, `:3161`, `:3126`), and (b) the `NSStatusItem` redraw loop in `AgentMenuBarExtra` that spins under connect/disconnect churn and blocks every `main.sync` in dispatch (FN-14 §2's `_updateReplicantsUnlessMenuIsTracking`). Per-channel queues or async hops, and coalesce/throttle the status-item update | T1 `general` | **large** | — | a connection's EOF frees its slot **while the main actor is blocked**; a full host **refuses** a new connection at accept instead of timing out in the backlog; **a tool call answers while the status item is redrawing**; transport tests stay green |
| FN14-3 | A click-triggered native `alert` is dismissable page state, not a wedged page: it must surface via `get_dialog`/`handle_dialog`, and a click that raises one must say the page was blocked rather than "nothing moved" (DEC-29: no suppress-default click mode) | T3 `general` | mid | — | an `ng-click`-style click that raises an alert appears in `get_dialog`, `handle_dialog` dismisses it, and the click's outcome names the block |
| FN14-4 | **One coordinate space per surface.** `get_element_handles` boxes are converted to content-view points (`CefViewportCoordinates.nativeBox`); `get_dom_outline` coordinates are **never** converted, because the distilled report bypasses `CefViewportCoordinates` entirely. On a zoomed page the same pixel has two different numbers in the two answers, and D2 gave both payloads a `viewport` — so a caller is one comparison away from mixing them. Decide: convert the outline report as a whole (a behaviour change for existing clients) or name the space in the descriptor | T3 `general` | mid | D2 | a zoomed page reports an outline `x` and an element `box.x` that agree (or the descriptor says which space each is in, and a test pins it) |
| FN14-5 | **The wall-clock bounds measure the scheduler, not the behaviour.** Three tests assert an elapsed time against a budget: `PageSessionTransportTests.swift:211` (3 s `waitUntil` over a real host and socket), `PageChangeTests.swift:235` (1 000 ms settle bound), `CefGracefulTerminationTests.swift:177` (0.2 s main-queue drain). All three pass in isolation and fail under load, because the settle loop checks its deadline *between* sleeps and one delayed interval overshoots. Either assert what the loop actually decided (interval count / poll count) or rename the bound a hang detector and set it well clear of any real latency | T3 `general` | mid | — | `./scripts/check.sh` passes on a loaded machine as reliably as on an idle one, or each bound carries a comment saying it is a hang detector and why its number was chosen |
| A1 | `$ref` + menu fixture acceptance (loop lands in FND-1) | T1 `general` | mid | FND-1 | menu opens and item clicks in one call; six one-shots still fail |
| B1 | Diff on `click` (`change.added`, handles) | T1 `general` | mid | FND-2 | menu items returned; `document_changed` sets `handles_stale` |
| C4 | `read_table` 500 rows + byte cap + `next_offset` | T2 `general` | mid | C3 | 500 rows < 2 s / 256 KB; cap cuts on a row |
| C5 | `wait_for_content_quiet` + `wait_for_rows` | T2 `general` | mid | I1a | postback not read as settled until body is quiet |
| C7 | Row-boundary reporting on handles | T2 `general` | fast | C3 | row-shaped read reports `rows_complete`/`next_row_offset` |
| D3 | `href` + `data_id` on handles and outline | T3 `general` | mid | — | Drive row exposes file id; no clipboard round trip |
| E3 | Read authority lease (`stale_authority`) | T3 `general` | mid | — | focus change during read returns data + stale flag; write still aborts |

### W3 — Postconditions

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| A2 | `run` policy **exhaustive** test + read-only demo | T1 `general` | fast | A1 | every catalogue tool wrapped as a step is allowed/refused strictly by grant |
| A3 | `run` audit envelope + activity row + skill entry | T1 `general` | mid | A2 | trace shows envelope and each step |
| B2 | Diff on `type_text`/`fill`/`select_option` + caps | T1 `general` | mid | B1 | form fill returns 4 kB-capped diff; `diff:"none"` does no reads |
| B3 | Stale-handle signal after document change | T1 `general` | fast | B1 | pre-change handle refused with current candidate |
| B4 | `expect` postconditions on `click`/`navigate` | T1 `general` | mid | B1, C5 | click that does not change URL fails with observed URL |
| B5 | No-op detection + hint | T1 `general` | mid | B1, B4 | disabled button and stale coordinate each fail with a cause |
| D4 | Canvas-rendered signal on text reads | T3 `general` | mid | — | Docs reads `text_source:"canvas"` with export hint |
| D5 | `press_key` modifiers/focus truthfulness + `focus` | T3 `general` | mid | — | every advertised modifier accepted or unadvertised |
| E2 | Opt-in `--idle-timeout` | T3 `general` | mid | E1 | idle client closes; in-flight client never evicted |
| E4 | `close_tabs(filter)` + teardown budget | T3 `general` | mid | — | 12 heavy tabs close in one call; app keeps answering |
| E5 | Ephemeral agent tabs + restore filtering | T3 `general` | mid | — | relaunch restores no agent tab, restores a kept one |
| F1 | `ElementKey` + synthesized selector | T2 `general` | large | D3 | two identical buttons distinguishable; `click` accepts all three |

### W4 — Truthful action

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| B6 | `explain_last_action` + no-op smoke | T1 `general` | fast | B5 | last call's outcome, evidence, diff, elapsed readable |
| C6 | Screenshot file output + text/DOM spillover | T2 `general` | mid | C1 | screenshot returns a path; file gone after session |
| D6 | `crab exec --json` one object + `--data` | T3 `general` | fast | — | `jq -r .data` works; `--json-legacy` keeps old scripts |
| D7 | Stale-bundle/toolset hash + read retry | T3 `general` | mid | — | stale CLI refused once with the fix; read retries once, write never |
| F2 | Re-render stability + stale-key candidate | T2 `general` | mid | F1 | key survives re-render; stale key refused with candidate |
| G2 | `call_id` + `crab trace` + `explain_last_action` | T1 `general` | mid | G1 | denied call traceable with policy, target, timings |
| H6 | `ask_user` kinds + `resume_hint` + attention | T4 `general` | fast | — | login ask surfaces; requests attention when inactive |
| H8 | `name_session` + cockpit tile | T4 `general` | mid | — | new tab shows label and origin, not title/full URL |
| I1b | Fixtures: injection, exfiltration, huge DOM, widgets | T2 `general` | large | I1a | fixture site serves every class deterministically |

### W5 — Address + observe

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| F3 | Shadow DOM + frame paths | T2 `general` | mid | F1 | shadow button and cross-origin OOPIF addressable |
| F4 | Rich widgets (hover, menu, drag, autocomplete, date, check) | T2 `general` | large | F1, B1 | each returns an outcome; unsupported widget refused |
| G3 | Build identity: version/build/toolset/pid/started | T1 `general` | mid | D7 | stale app/CLI refused with fix; `doctor` names all three |
| G4 | Event completeness (takeover/reclaim/download/…) | T1 `general` | mid | — | shared tab's takeover visible on the stream |
| H1 | `SKILL.md` + tool-name gate against `ToolCatalog` | T4 `general` | mid | A1, C3 | skill-only agent completes menu and table tasks |
| H7 | Takeover / hand-back | T4 `general` | mid | H6 | takeover focuses agent tab, pauses, hands back |

### W6 — Onboarding + corpus

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| H2 | `crab skill install` + per-client dirs | T4 `general` | mid | H1 | one command installs; modified file gets `.bak` |
| H3 | One-click board: Claude Code + Codex | T4 `general` | mid | H2 | one click writes valid config; second write idempotent |
| H4 | One-click board: Cursor, VS Code, Zed, OpenCode | T4 `general` | large | H3 | each golden config passes; unknown keys survive |
| H5 | Connection verification from `clientInfo` | T4 `general` | mid | H3 | row flips Connected only on real `initialize` |
| H9 | Session timeline (**HITL**, only if DEC-B3b) | T4 `general` | large | H8 | a person answers "what did it do?" without a log |
| I2 | Golden traces + calls/tokens budgets | T7 `general` | mid | I1b, G2 | fixture within budget; >20% drift fails |
| I3 | Adversarial assertions | T7 `general` | mid | I1b | injection is data; `file://`, cross-profile, clipboard, credentials, upload refused |
| I4 | Version fingerprint | T7 `general` | fast | G3 | stale bundle fails suite with the fix |

### W7 — Release

| ID | Work | Role | Tier | Depends on | Done when |
|---|---|---|---|---|---|
| J1 | Notarized artifact | **human** | — | Repo owner | `spctl -a -vv` accepts on a clean Mac |
| J2 | DMG + brew cask | T7 `general` | mid | J1 | `brew install --cask crabscape` on a clean account |
| J3 | Stow release origin + `If-Match` manifest | T7 `general` | mid | J1, J2 | DMG/manifest over HTTPS with static fallback |
| S0 | Bundle + resolve the `stow-s3` CLI *(missing from the breakdown)* | T7 `general` | mid | — | `stow-s3` v0.3.3 vendored arm64/x86_64, SHA-256 pinned; every Mach-O signed with the app's team; `StowBinary.resolve` mirrors `AgentMCPConfiguration.resolve`; absence or signature mismatch fails closed to local with one stderr line |
| J4 | Stow binary bundle + `ToolArtifactStore` seam | T7 `general` | large | S0, C6 | contract passes local + workspace store; missing binary falls back |
| J5 | Team archive (**HITL**) | T7 `general` | mid | DEC-B3/B6 | explicit export produces verified portable bundle |

**J4 was blocked on a slice the breakdown dropped.** `S0` *is* defined — at
`browseros-learnings.md:505`: bundle/vendor the `stow-s3` CLI (v0.3.3, SHA-256 pinned), sign every
Mach-O, mirror `AgentMCPConfiguration.resolve`, fail closed to local. The breakdown's slice catalogue
simply omitted it. It is now row `S0` below, and J4 depends on it.

---

## 9. Scope (hard)

**In:** FND-1/2, G1, I1a, C1–C7, D1–D7, E1–E5, A1–A3, B1–B6, F1–F4, G2–G4, H1–H9, I2–I4, J2–J5.

**Out:**

- **J1** — HITL, human-owned, blocked on credentials (DEC-4).
- **J4** — blocked on `S0` (now a row), not dispatchable until `S0` lands.
- **J5** — post-release.
- Any new external dependency; any hosted storage beyond Stow-s3.
- Re-litigating WS-J…WS-Y.

**Minimal product surface (v1 limits).**

| Surface | v1 limit |
|---|---|
| `run` | no nesting; `$ref` to earlier steps only; policy = union; one audit envelope + per-step rows |
| `change` diff | 4 kB, element-boundary cut, `truncated: true`; `diff:"none"` = zero reads |
| `read_table` | 500 rows, 256 KB, row-boundary cap, `next_offset` |
| `get_page_text` | 100 KB per call, `offset`/`next_offset`, no UTF-8 split |
| `grep_page` | literal only; large results → file path |
| pane width | 320–2400 px continuous, presets preserved (**DEC-6**) |
| `ElementKey` | role + name + ordinal + path hash; CSS selector synthesized |

---

## 10. Risks and backout

| # | Risk | Signal | Response |
|---|---|---|---|
| R1 | `ToolCatalog.swift` merge bottleneck | two lanes blocked on one file | **Single writer** per wave (T1); T2/T3/T4 send reviewed patches |
| R2 | D1 migration corrupts workspaces | old workspace fails to decode, or a v6 build silently drops custom widths | DEC-6 + DEC-16: additive `customWidth`, `decodeIfPresent`, **schema 6 → 7** with `case 6:` + `migrateV6`; migration test before merge; backout = revert `current` to 6 and drop the field, presets still work |
| R3 | Fixtures arrive after their dependants | lanes invent private fixtures | I1a is in **W0**; a wave does not open without it |
| R4 | Policy drift (new tool bypasses capability map) | a tool missing from `PolicyEngine` | full-catalogue `run` policy test; seam review for `PolicyEngine`/`AuditLog`/`SessionGrant`/`AgentSessions` |
| R5 | Fixture flakiness | intermittent gate failure | deterministic seed; **exclude, never weaken** |
| R6 | "Model tier" is fictional in this harness | only `explore`/`general` exist | Tiers are effort guidance only; do not claim heterogeneous models. Escalation = narrower brief + second reviewer |
| R7 | A wave goes horizontal | nothing demoable at gate | Gate requires the wave's demo artifact; no demo, no gate pass |
| R8 | Catalogue growth (55 → ~65 tools) strains schema tests | `ToolCatalogTests` churn | batch schema additions per wave; use the `unimplemented` ledger to hide incomplete tools |
| R9 | D1 renders the preset while the tool reports a custom width | compile-clean, wrong pixels | `viewportWidth` is the only render input; a test asserts a custom width changes the rendered frame, not just the payload |

**Backout.** Trunk-based, short-lived branches, no long-lived workstream branches. A failed wave
reverts as one branch. `ToolCatalog.unimplemented` is the feature-flag equivalent: an incomplete tool
stays hidden rather than shipping half a contract.

---

## 11. Rubric / acceptance

| Key result | Wave that proves it | Criterion |
|---|---|---|
| KR1 | W2 (A1) | one call opens the menu and clicks an item |
| KR2 | W0 → W3 (FND-2, B1–B5) | five action tools carry `change`/`outcome`/`call_id` |
| KR3 | W1 → W4 (C1–C6) | every read respects its stated cap; no base64 in tool output |
| KR4 | W0, W4 (G1, D7, G3) | every error has a code; stale bundle refused with the fix |
| KR5 | every gate | `./scripts/check.sh` green; README count == executed count |

### Stop-conditions (hard, per learnings note)

These are not risks to monitor — they are **gate failures**. If one is observed, the wave does not
pass, regardless of test count.

| Wave | Stop if… |
|---|---|
| W0 (run) | any step executes without its own capability check, or a read-only session reaches a mutating step through `run`. The policy test must enumerate the **whole catalogue** through `run`, not a sample. |
| W0 (diff) | median `change` payload > 2 kB, or p95 added latency > 150 ms. More than 20 `added` on one click means the **key is wrong** — fix the key, never raise the cap. |
| W1 (spillover) | a spill file outlives its session, is world-readable, or appears in `DiagnosticsExport`. |
| W3 (no-op) | a legitimate action (focus-only click, checkbox that changes only an icon) is reported as a no-op. A false no-op is worse than a missed one. |
| W3/W5 (address) | a synthesized selector is not unique and the code picks one anyway. Return `ambiguous: true` + candidate count instead. |
| W3 (capacity) | eviction can kill an in-flight call; a stale read can authorize a write; ephemeral tabs can drop a tab the person kept. |


---

## 12. Verification

Per wave, in this order:

```bash
./scripts/check.sh                  # seam, log hygiene, threat model, no-ambush, build, tests, test count
```

**What the gate actually is — do not overclaim it.** `check.sh` runs `swift build`, `swift test` and
the count ratchet; it does **not** build or launch a bundle and runs **no smoke**
(`scripts/check.sh:26-92`). CI runs only `check.sh` (`.github/workflows/check.yml:38-39`). Bundle
smokes are manual, aggregated by `scripts/local-smoke.sh:28-33` (which needs a prebuilt bundle).

So each wave has two distinct obligations:

1. **Automatic:** `./scripts/check.sh` green. This is the only thing CI enforces.
2. **Manual, recorded in the ticket:** the wave's smoke run against a built bundle, with its output
   pasted in. A smoke that is not run is not a gate — it is a wish. New smokes should be added to
   `local-smoke.sh:28` so the next person runs them.

Anything that must be *automatically* enforced has to be a `swift test`, and the repo's idiom for
page behaviour in unit tests is `FakeEngineTab` state (`FakeEngine.swift:146-200`), **not** HTML.
There is no precedent for a Swift test that serves a page; do not invent one for I1a.

Plus the wave's own smoke, which must be a **committed script**, not a manual repro. Script names
below are the canonical ones from the learnings note — use them, do not invent new ones:

| Wave | Additional gate |
|---|---|
| W0 | build a **dedicated** bundle — `CRAB_BUNDLE_PATH=dist/CrabScape-Run.app ./scripts/bundle.sh` (never the default: `bundle.sh` `rm -rf`s its target at line 70 and `dist/CrabScape.app` is the bundle the user's live app runs from) — then `CRAB_BUNDLE=dist/CrabScape-Run.app ./scripts/run-smoke.sh`, and `crab run --steps '[…]'` audited end to end |
| W1 | `grep_page` on a 100 KB fixture returns a path, not the body |
| W2 | `scripts/diff-smoke.sh` (menu `change.added` with handles; one-shot path recorded as still failing) |
| W3 | `scripts/no-op-smoke.sh` (disabled button, stale coordinates, no-op download, validation error) |
| W4 | `scripts/observability-smoke.sh` (every error has a code; trace timings; stale bundle refused) |
| W5 | `scripts/address-smoke.sh` (re-render, identical buttons, shadow DOM, iframe, hover/right-click menu, drag) |
| W3/W4 | `scripts/capacity-smoke.sh`, `authority-smoke.sh`, `close-tabs-smoke.sh`, `ephemeral-smoke.sh` |
| W6 | skill-only agent completes menu + table; golden-trace drift > 20% fails |
| W7 | `spctl -a -vv` on a clean Mac |

---

## 13. Deliverable

A sequence of **eight mergeable branches**, one per wave, each green on `./scripts/check.sh`, each
carrying its demo artifact in the PR body. Wave branches are independent; within a wave, rows marked
`‖` may land as separate commits or one branch at the wave owner's discretion.

Not one giant PR. Not a long-lived feature branch.

---

## 14. Execution gate

**This document is a plan. No implementation has started.** Plan mode applies until the user says
execute.

"Execute" means: run **W0** to gate G0, then stop and report. Live status on branch `w0`:

- **I1a** — landed (fixtures, `run-smoke.sh`, `local-smoke.sh` entry). Smoke passes only once FND-1's bundle is built; that is the gate demo.
- **FND-1** — landed, code-reviewed by the orchestrator. The review found one real gap — the union check resolved step profiles from arguments *as written*, so a `tb_` handle (the normal addressing form) skipped rule 3; fixed in `22be3c8` with the discriminating test. `RunToolTests` 20/20 green.
- **BL-1** — landed, reviewed, committed (`caa731f`): `@Sendable` closures + the channel's callback contract; production audit clean. Its ratchet proposal is recorded as **BL-3** (post-G0) with the exact call-site list.
- **BL-2** — landed, reviewed, committed (`b3f324a`): matching was genuinely broken cross-spelling (a legacy punycode rule silently stopped blocking the unicode spelling); `normalisedHost` now owns the canonical form. The 4.3 s "slow test" was XCTest's first-failure machinery.
- **FND-1 integration debt found by BL-1, both fixed and committed**: `run` has no controller verb by design — its own category in `AgentVerbSurfaceTests` (`31e1941`); three test hosts silently shared `$TMPDIR/crab-501.sock` via the 104-byte `sockaddr_un` fallback (`7d97db4`).
- **The full suite is green for the first time**: 826 XCTest + 1 004 swift-testing = **1 830 executed, 0 failures** — executor trap, IDN regression, verb map and socket flake all cleared.
- **FND-2** — **landed 2026-11-02** (envelope + mutation generation + diff on the whitelist; `PageChangeTests`, `CefMutationGenerationTests`, `ToolOutputTests`); committed in `bfba383` by the repo owner mid-flight — content verified against the tree by the orchestrator. Menu-fixture `change` measured **444 B** against the 2 kB stop; the no-`attributes` trap and the `typeof` guard verified in code, each test-pinned. Accepted deliberately: `verified:"none"` covers *not asked / reads failed / nothing moved*, distinguished by `evidence` — naming "nothing moved" is **B5's** job, which is the wave structure absorbing it. Scope handoffs: `mutation_gen` rides only the element-handles report (**C2/C3** extend it); `summary`/`full` identical and honest about it (**B2** gives `full` meaning); `call_id` not yet on the audit entry (**A3/G2**).
- **G1** — **landed and committed (`247d481`)**: 86 cases across nine types, exhaustive per-type switches (a new case breaks the *build* until classified), per-case `retryable` from each error's own documented repair, prose byte-identical, `reply_too_large` on the backstop. Reviewed by the orchestrator: exactly one `default:` (the honest `unknown`), 80 case arms, `structuredContent` only on failures. One note for **G2**: `structuredContent` belongs to a later MCP revision than the `2024-11-05` the server advertises — additive fields are invisible to old clients, so nothing breaks, but the revision bump is a decision G2 should own.
- **Gate G0 — GREEN, 2026-11-02.** `./scripts/check.sh`: ALL GATES PASSED, 1 874 tests executed and documented. Demo artifact (`CRAB_BUNDLE=dist/CrabScape-Run.app ./scripts/run-smoke.sh`): **one `run` call, three steps (open_tab → click summary → click Export), status `ok` in 136 ms, all steps ok, and `get_page_text` carries `MENU-ACTION-RECORDED: export`** — the multi-step composition is what did the work; the fixture's menu was deliberately closed beforehand so the run's own step re-opened it. Neither watch-item flake fired.

**W0 is complete.** Six rows landed (I1a, FND-1, FND-2, G1) plus two baseline rows the wave discovered (BL-1, BL-2) and three integration fixes the orchestrator owned (the `tb_` union gap, the verb-map debt, the shared-socket flake). Twelve commits on `w0`, each reviewable alone.

**W2 began 2026-11-03, immediately after gate G1 closed** (check.sh green at 2 042,
`capacity-smoke.sh` PASS — after a harness fix, `9951e78`, for a `makefile`-holds-the-descriptor bug
that made a correct browser look like a leaking one — and the five live probes green against a
dedicated bundle, `292066d`). The wave's first round is **`FN13-7` ∥ `FN13-3`**, which are
file-disjoint (`AgentSurfaceHost` + `CrabApp`/`Features` versus `CrabCLI`/`CrabCLIKit`) — the file
map, not the `‖` marks, chooses the pairing, exactly as W1's chain did. Remaining W2 rows queue
behind them: `A1` ($ref), `FN14-3` (alert-as-state), `FN14-4` (coordinate spaces), `FN14-5`
(wall-clock bounds), `FN13-2` already landed.

- **FN13-3 — landed and committed (`0e56032`).** `@file:<path>` as the value of `key=value`, read
  by the executable before it connects: the file's content is the value with exactly one trailing
  line ending removed; missing, unreadable, empty and non-UTF-8 files are four distinct errors that
  name the argument, never a silent empty value. The tokenizer's escape rule is now precise rather
  than convenient — `\"` and `\\` escape, any other backslash is literal (so `a\nb` is no longer
  `anb`), single quotes stay literal, and a trailing backslash is refused as either undoubled or
  the mark of a line the terminal cut short. 16 new tests plus `scripts/file-value-smoke.sh`,
  which drives the real CLI: a multi-line file value round-trips byte-identically, the quoted repl
  backslash survives, and a broken reference exits 1 before taking a slot. One real defect came
  out of the tests rather than review: `\r\n` is a single Swift grapheme cluster, so `dropLast(2)`
  stripped the character before it — pinned by test and by the smoke's byte comparison.
  Gate: `./scripts/check.sh` **ALL GATES PASSED — 2058 executed (908 XCTest + 1 150
  swift-testing)**, README 2058. The PTY raw-mode half of §3 stays with the client driver (the
  skill), as the triage table says; `crab run --steps -` already carries its own stdin escape for
  a long step envelope, which is why the reference is `key=value` only.

**W1 is executing — as three rounds of two, not six-wide.** The rows are slice-parallel but not file-parallel: `ToolCatalog`/`AgentSurfaceHost`/`BrowserSnapshot`/`EngineTab` are shared by up to five rows, and C1 and C3 **both** move the tool-count ratchet. The hot-file rule (§5's parallelism guard) therefore wins over the `‖` marks, and each round is reviewed and committed before the next starts:

| Round | Rows | Why this pairing |
|---|---|---|
| 1 **complete** | `D1` (`1f67dd7`) ∥ `E1` (`12047d6`) | Different subsystems; the one shared file (`AgentSurfaceHost`) was hunk-split into two bisect-safe commits — D1's standalone state built green and the reassembled file verified byte-identical by checksum. Boundary run: **843 + 1 046 = 1 889, all green.** E1's addendum found the FN-13 §1+§4 root cause → row **FN13-7** (W2). One cosmetic residual: `doctor-smoke.sh`'s settled-count can pass while a one-shot's tail closes; if it flakes, grep for `reserved:` in that loop |
| 2 **complete** | `C3` (`26cd4ac`) | The planned `C3 ∥ D2` pairing does not survive the file map: they share **three** files (`CefInjectedScripts`, `EngineTab`, `BrowserSnapshot`). Round 1's split worked because it was one file with one hunk; three would be a botched merge waiting to happen — and C3 moves the count (56→57), so it must not race anything. `C3` also carries `RELEASE-THREAT-MODEL.md`, which is a security document and needs its own entry, not a drive-by bump |
| 3 **complete** | `D2` (`dd8acde`) | Sequential by the same argument. Every remaining W1 row touches `BrowserSnapshot` + `AgentSurfaceHost`, so the `‖` marks are slice-level only — the file-level truth is a chain |
| 4 **complete** | `C2` (`07934aa`) | Same |
| 5 **complete** | `C1` (`ac3fbc3`) | The last tool (57→58). **W1 complete: 892 + 1 150 = 2 042, 0 failures.** |

**W1 is therefore a chain, not three rounds of two.** The plan's `‖` marks described *slice*
independence, which is real — no row depends on another's behaviour. But the orchestrator's
parallelism rule is file-level, and at file level these five rows are a line: `BrowserSnapshot` and
`AgentSurfaceHost` are touched by all of them, and `CefInjectedScripts`/`EngineTab` by most. Running
them concurrently would have meant hunk-splitting three files per pair, twice, with a tool-count
ratchet crossing both. That is more merge risk than the wall-clock saving is worth, so the chain is
deliberate rather than a fallback.

**FIELD-NOTES-14 pre-empted round 2.** Two of its four findings are the live driver's blocker, and both
landed ahead of `C3`/`D2`:

- **FN14-2 — landed and committed (`6c8c582`), verified bisect-safe** in a clean worktree at that
  commit (`swift build` green; `CrabCLIKitTests` 50/50). Every CLI stderr write goes through one
  non-raising `write(2)` helper; `SIGPIPE` is ignored once, process-wide, because a write to a pipe
  whose reader has exited kills the process by signal *before* `write` can return `EPIPE` — the same
  failure one layer below the `NSException`. The refusal decision moved to `CrabCLIKit.ConnectionRefusal`
  so the branch is testable without a process, and it still passes `AgentStatus.capacityRefusalMessage`
  through untouched rather than restating it. Two reviewer corrections: the dead `#elseif canImport(Glibc)`
  branch (the repo hardcodes `Darwin.write`), and the README count was bumped mid-slice against both
  briefs — the count moves at the gate only.
- **FN14-1 — landed 2026-11-03.** `AuditLog.load` tail-reads only the newest ring and the replay runs on a dedicated serial queue, off the handshake path. The `PageChangeTests.swift` hunk was reviewed rather than waved through: its 1.2 s wall-clock ceiling flaked at 1 227 ms under the full suite because one slow page read can land after the 400 ms settle budget. The guard now allows 2 s — still far below runaway — and the replay test waits up to 5 s for its off-handshake delivery.

- **A suite-killing test bug, found while verifying the above (`d0daee6`).** `CLIStderrTests.pipePair()`
  checked `pipe(2)` with a **non-fatal** `XCTAssertEqual`. When `pipe(2)` failed, the test carried on
  with the descriptors still at their initial value and read **fd 0** — the runner's stdin, which never
  reaches EOF. A test that hangs is worse than one that fails: it reports nothing, burns the gate's
  budget, and holds SwiftPM's build lock, so it blocks every other build too. Independently confirmed —
  the FN14-1 agent hit it three times and had to skip the test by name to get a run through. The helper
  now skips on `pipe(2)` failure and on a pipe landing on a standard descriptor (which means the
  runner's stdio is closed, and closing it here would take the harness's channel, not the test's).

- **`C3` — landed and committed (`26cd4ac`).** Reviewed personally: the row scope is structural (a data
  row is a `tr` whose parent is the table's own `tbody`, so `tfoot`/`thead`/nested rows are excluded
  without naming any of them, and `row_selector` is applied with `Element.matches` to those rows only);
  `next_offset` advances only for a row actually returned, so a partial row can never be handed back
  as a whole one and `truncated ⇔ next < total`; the byte budget is enforced where the DOM is walked
  and the first row of a read is always returned, so a paging caller cannot loop. Three refusals stayed
  three facts (`no_such_table`, `not_a_table`, `invalid_selector`) instead of collapsing "matched
  nothing" into "not a table". Verified independently: **866 + 1 080 = 1 946, 0 failures.**
- **Practice change: the README count now moves with every row, not only at a wave gate.** `main` is
  the push target and CI runs `check.sh` on push, so a stale documented count is a broken build waiting
  for the next push. The "gate only" rule was written when each wave lived on its own branch; it is
  superseded here, and `26cd4ac` carries the count to 1 946.

- **W1 complete, 2026-11-03 — 892 + 1 150 = 2 042 executed, 0 failures.** All six rows landed, each
  reviewed personally at the security boundary rather than on report: D1's schema migration and its
  two width gates, E1's provisional accept and confirm-at-initialize, C3's structural row scope and
  cursor arithmetic, D2's page-side boolean computation, C2's frame header and byte slice, C1's
  agent-out path containment and file modes. Two rows were sent back once each for a real gap (D2
  shipped the flags without the per-viewport result the contract required; C2 stopped at a genuine
  seam blocker and was right to).
- **Gate G1 is delegated, one runner only.** The orchestrator and the second agent share one `.build`;
  two suites at once produced a phantom "1 issue" earlier in the wave that cost a full investigation.
  So the orchestrator verifies each row, and the gate is run once, by one process, and its number is
  reported back. A gate reported green by whoever happens to be idle is still a gate; two concurrent
  gates are two unreliable measurements.
- **Three load-dependent timing flakes are on the record, not fixed:** `PageSessionTransportTests.swift:211`
  (3 s), `PageChangeTests.swift:235` (1 000 ms settle), `CefGracefulTerminationTests.swift:177` (0.2 s
  main-queue drain). All three green in isolation; all three measure wall-clock, so under load they
  measure the scheduler rather than the behaviour. `settled_ms` is `elapsedMs`, and the settle loop
  checks its deadline *between* sleeps, so one delayed interval overshoots the budget it is asserted
  against. Widening the bounds would hide the ambiguity; the honest fix is to assert the loop's
  decisions or to name the bound a hang detector. Recorded as a row rather than patched per failure.
- **Gate G1 ran, 2026-11-03 — and the five live probes are green.** `check.sh`: ALL GATES PASSED,
  **2 042 executed (892 XCTest + 1 150 swift-testing)**, README 2 042. `capacity-smoke.sh`: green
  against a dedicated `dist/CrabScape-W1.app` — `crab exec` fits beside four idle holders, the
  reserved slot is named, refused only when truly full, and released when the holder leaves.
  `scripts/w1-demo-smoke.sh` then drove the five W1 features over one live surface: `grep_page`
  returned a **path** (242 B, mode 0600, under the session's own `agent-out/`) rather than a body;
  `get_page_text` rebuilt 216 B from 4 slices at a stable `mutation_gen`; `read_table` walked
  1 000 rows in 10 calls with no footer and no repeats; `get_element_handles` reported
  `viewport 1009×768` with 884 clipped and 116 in-viewport cells; and `set_pane_width width_px=900`
  was still stored on its pane after a relaunch against the same support directory.
- **The capacity probe is load-sensitive, and that is recorded rather than patched.** It failed
  twice ("timed out waiting for the reserved slot to be released again", 10 s budget) and passed on
  the next two runs against the same bundle; when it passes the release takes **0.05 s**, so the
  failures were not a near-miss on the bound but a stall of the whole cleanup path. Same family as
  the three timing flakes above: it measures wall-clock, so under a saturated machine it measures
  the scheduler. A longer budget would hide it; the honest fix is to find what blocks cleanup.


Each agent is told which regions the other owns and to retry-not-fix on build races. Gate G1 (W1's) runs after the last row (`C1`): `check.sh` green, README bumped, `capacity-smoke.sh`, and a live demo probe against a dedicated bundle — `set_pane_width width_px=900` surviving relaunch, `grep_page` returning a path not a body, `get_page_text` reconstructing across offsets, `read_table` walking 1 000 rows, `is_clipped` visible without a screenshot.

I1a first because FND-1's smoke needs a page. FND-1 before FND-2 because the diff envelope rides the
`run` result. G1 last because it touches the same `MCPServer`/`MCPToolWire` as FND-2's envelope.

W1 order: `D1`, `C3`, `C2`, `C1`, `D2`, `E1` — all parallel-safe now that E1's recon has landed.

The specs are in [`w0-w1-execution-spec.md`](w0-w1-execution-spec.md).

---

## Sources

- [`engineering-breakdown.md`](engineering-breakdown.md) — slice catalogue, demos, definition of done
- [`w0-w1-execution-spec.md`](w0-w1-execution-spec.md) — file-level specs for W0 + W1
- [`browseros-learnings.md`](browseros-learnings.md) — WS-J … WS-Y, locked decisions DEC-B*
- `FIELD-NOTES-12.md` — measured read costs (57k rows, ~45 min); drives C1–C4 ordering
- `Sources/AgentSurface/MCPServer.swift:270-281` — tool failures are `isError` text, not JSON-RPC errors (DEC-14)
- `Sources/CefEngine/CefEngineTab.swift:801-805` — `documentVersion` moves only on navigation start (DEC-21)
- `Sources/AgentSurface/ToolCatalog.swift` — 55 tools; `unimplemented` ledger at line 497
- `Sources/BaseKit/Window.swift:21` — `PaneWidthMode: String, Codable, CaseIterable` (DEC-6)
- `Sources/BaseKit/Window.swift:108` — `decodeIfPresent(PaneWidthMode.self) ?? .contain` (migration precedent)
- `Sources/AgentSurface/PolicyEngine.swift:315` — `set_pane_width` capability mapping
- `Sources/CrabCLIKit/ToolOutput.swift:5` — `{tool, provenance, data, note?}` envelope (D6)
- `scripts/check.sh` — the single gate, incl. documented-test-count ratchet
- `FIELD-NOTES-11.md` — the repro A1 must fix
