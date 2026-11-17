# W0 + W1 execution spec — file-level, dispatch-ready

> **Authority update (2026-11-18):** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. This is a historical proposal; its slices and IDs are contract/evidence references, not a queue.

Status: **planning output, 2026-11-02.** Companion to
[`orchestration-pipeline.md`](orchestration-pipeline.md); decisions DEC-21…27 there are applied here.
Scope is exactly the rows the six recon lanes covered: **W0** (FND-1, FND-2, G1, I1a) and **W1**
(C1, C2, C3, D1, D2, E1).

No code has been written. Every claim below is cited to the current tree.

**Coverage honesty:** C3, D1, FND-1, FND-2, G1 and I1a are fully recon-verified. **C1, C2 and D2 are
partially** (the read seam and script idiom are known; the specific script does not exist). **E1 is
not recon-verified** — `AgentSessions.swift` has no capacity constant, and no lane inspected the
client table. E1 needs one short recon pass before it is dispatchable; do not start it from this
document alone.

---

## 0. The one mechanism three rows depend on

DEC-21. `elementHelpersJS` (`Sources/CefEngine/CefInjectedScripts.swift:233-313`) is spliced into
every element-touching script. Add to it:

```js
// Idempotent: every script re-splices this block, but one observer is installed per document.
if (!window.__crabMutationGen) {
  window.__crabMutationGen = 0;
  try {
    new MutationObserver(function () { window.__crabMutationGen++; })
      .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  } catch (e) { /* a page that forbids observation simply reports 0 */ }
}
```

Then every report includes `"mutation_gen": window.__crabMutationGen`. Three consumers:

| Consumer | Use |
|---|---|
| `document_changed` (FND-2) | gen after ≠ gen before |
| settle loop (FND-2) | poll until gen unchanged 2×50 ms, or 400 ms total → `settled_ms` |
| read cursor (C2, C3) | `next_offset` is valid only while the echoed gen matches |

**Why not `documentVersion`:** it increments only on the navigation-start edge
(`CefEngineTab.swift:801-805`), so an SPA re-render or an XHR row swap leaves it unchanged — the exact
class in FIELD-NOTES-12 §5–6.

**Cost:** O(1) per mutation batch, no record retention. It must not observe `data-crab-h` writes
(attributes on elements would self-trigger); either observe `childList`/`characterData` only, or
exclude the attribute filter. Prefer `childList: true, characterData: true, subtree: true` and drop
`attributes` — a class change is a mutation, but self-triggering on our own handle stamping is worse.

---

## W0-1 · FND-1 — `run` executor (loop, no `$ref`)

**Contract** (DEC-13 + DEC-25 + DEC-26)

- Tool name `run`, one parameter `steps`: a **JSON string** holding `[{tool, arguments}]`. The
  transport refuses arrays and objects (`MCPServer.swift:239-253`, `MCPProtocol.swift:184-195`), so a
  string is forced — same shape as `ask_user.options` and `submit_work.tab_ids`.
- 1…50 steps. `steps` ≤ 32 768 bytes (the `source_quotes` precedent).
- Every step is validated through `ToolCatalog.validate` **at envelope time**, before any dispatch.
- Every step's capability is checked against the session grant **at envelope time**. `run` itself maps
  to `read:sidebar` — the weakest capability — so a `run` can never exceed what its steps authorize.
- Nested `run` is refused. `$ref` is **not** implemented in this row.
- Result `data`: `{status: ok|failed|timed_out|denied, steps:[{index, tool, ok, data, note, error}],
  elapsed_ms, failed_step?, change?}`. A failed step **stops the run** and is reported in-band with
  `status:"failed"` — not thrown, because a throw becomes one `isError` text blob
  (`MCPServer.swift:270-281`) and discards the completed steps.
- Steps execute by re-entering **`dispatch`** (`AgentSurfaceHost.swift:1124`), never `call` (`:718`).
  `call` re-audits, re-reports activity and re-evaluates policy per invocation — N steps would produce
  N audit rows and N activity pairs.

**Files**

| # | File | Change |
|---|---|---|
| 1 | `Sources/AgentSurface/ToolCatalog.swift` | descriptor in `acting` (before `:472`); `validateRun` beside `validateClick` (`:1648`); constants beside `:1002-1085`; `case "run"` before `default:` at `:965` |
| 2 | `Sources/AgentSurface/PolicyEngine.swift` | `"run": .readSidebar` in `toolCapabilities` (`:265-378`) — deliberate, see DEC-25 |
| 3 | `Sources/AgentSurface/AgentSurfaceHost.swift` | `case "run"` before `default:` (`:1933`); `runSteps(...)` helper beside `clickElement` (`:2100`); union check in `perform` before dispatch; result payload struct beside `ScrollToolPayload` (`:2845`) |
| 4 | `Sources/CrabCLIKit/CLIArguments.swift` | `CLICommand.run(steps:json:)` (`:7-34`), parse arm (`:80-99`), `parseRun` beside `parseExec` (`:199-223`) |
| 5 | `Sources/CrabCLI/main.swift` | `case .run` after `.exec` (`:518`); reuse `connect` (`:222`) + `printToolResult` (`:341`); usage (`:304-329`) |
| 6 | `Sources/CrabCLIKit/ToolCallDeadline.swift` | `"run"` arm: `min(125, timeout_ms/1000 + 5)` |
| 7 | `RELEASE-THREAT-MODEL.md` | `Tool count: 55` → 56 (`:75`) **and** a `- \`run\`` bullet (`:93+`) — the gate counts descriptors whether or not they are hidden |
| 8 | `README.md:398` | executed test count |

**Tests**

- `ToolCatalogTests.swift`: `actingNames` (`:55`), `actingHappyPath` (`:68`), required args
  (`:420-461`), counts **41 → 42** and **55 → 56** (`:372-383`), concatenation (`:344-365`).
- `PolicyEngineTests.swift`: `expectedActingToolCapabilities` (`:326-363`).
- New `Tests/AgentSurfaceTests/RunToolTests.swift`, swift-testing, modelled on
  `WaitForNavigationTests.swift:12-60`.
- The union test is the important one: **every** catalogue tool, wrapped as a single step, is refused
  or allowed strictly according to the grant — enumerated over `ToolCatalog.all`, not sampled.

**Traps**

- Insert the dispatch case **before** `default:` or the call answers `unknownTool("run")` despite
  being advertised.
- `unimplemented` is **not** an exemption: the threat gate scans descriptors in source.
- Adding the tool changes the toolset digest (`AgentSurfaceHost.swift:2721`) — a running build will
  report "the app bundle is older than the CLI". Expected, not a bug.
- The audit row for `run` digests the whole `steps` string, which contains URLs. Confirm this against
  `scripts/check-log-hygiene.sh` before merging.

---

## W0-2 · FND-2 — `call_id`, `outcome`, `change` on `click`

**Contract**

- `ToolResult` gains three optional fields (`ToolCatalog.swift:25-42`): `callID`, `outcome`, `change`.
  Optional keeps old decoding intact.
- `callID` = the activity UUID, stamped in `call` **after** `perform` returns (DEC-23). Nothing is
  threaded through `AgentPageActing`.
- `outcome` = `{delivered, changed, verified, evidence}`; `verified` ∈ `none|dom|server|navigation`
  (DEC-B13). Never collapsed.
- `change` = `{url_changed, title_changed, document_changed, added, removed, counts, truncated,
  settled_ms}`. `added`/`removed` entries carry `role`, `name`, `handle`.
- `diff` argument on the tool: `none|summary|full`, default `summary`. `none` does **zero** reads.
- Fingerprint source (DEC-B2a): `agentPageElements` before/after, `maxHandles: 120`, boxes ignored,
  keyed by `role + \u{1F} + normalisedText(≤80) + \u{1F} + ordinal`.
- Caps: 20 added + 20 removed, 120 chars each, 4 kB total, `truncated: true`.
- Whitelist: `click`, `click_at`, `type_text`, `fill`, `set_field`, `press_key`, `select_option`,
  `handle_dialog`. `pageClick` is shared with `press_key`, so both gain the fields together.

**Files**

| # | File | Change |
|---|---|---|
| 1 | `Sources/AgentSurface/ToolCatalog.swift` | `ToolResult` fields (`:25-42`); `diff` param on the whitelisted descriptors |
| 2 | `Sources/AgentSurface/AgentSurfaceHost.swift` | stamp `callID`/`outcome`/`change` in `call` (`:790`); before/after capture around dispatch; settle loop |
| 3 | `Sources/AgentSurface/BrowserSnapshot.swift` | `pageClick` (`:810-835`) + `PageClickPayload` (`:827`); `change` payload type |
| 4 | `Sources/Features/BrowserController.swift` | `agentClick` (`:5137-5151`) — the only place with tab + element + timing; expose a fingerprint read |
| 5 | `Sources/CefEngine/CefInjectedScripts.swift` | mutation generation (§0); `mutation_gen` in the handles report |
| 6 | `Sources/EngineBridge/EngineTab.swift` | `EngineElementHandles` + `mutationGen` (`:970-1072`) — additive, defaulted, mirroring `invalid_selector` (`:1066-1071`) |
| 7 | `Sources/CrabCLIKit/ToolOutput.swift` | surface `change`/`outcome`/`call_id` in human output (`:14-38`) — otherwise they are invisible outside `--json` |

**Tests**

- `BrowserSnapshotTests.swift:1040-1068` asserts the exact click payload key set — must be extended.
- `ToolOutputTests.swift:7` is a fixed envelope literal — must be extended.
- New `PageChangeTests`: added / removed / reordered / text-change / URL change / document change /
  caps / exact-fit-is-not-truncation.
- A test that `diff:"none"` performs **no** page read (assert on the fake engine's read count).

**Traps**

- `click_at` uses a different payload and `.appState` provenance (`AgentSurfaceHost.swift:1633`);
  applying the field to `click` alone widens an existing asymmetry. Include it or state why not.
- `outcome` must not record "unverified" as `allowed` in audit by accident — audit is three-valued
  (`AuditLog.swift:31-35`). Map explicitly.
- Median `change` payload > 2 kB or p95 > 150 ms is a **stop**, not a tuning exercise.

---

## W0-3 · G1 — typed errors

**Contract** (DEC-14 + DEC-20)

- `structuredContent` on the tool result carries `{code, retryable, hint, target,
  missing_capability}`. `content[0].text` keeps the prose; `isError` is unchanged.
- Codes: `snake_case` on the wire, `camelCase` in Swift. One mapping function, tested both ways.
- Coverage: `ToolCallError` (8), `PolicyDenial` (2), `AgentPageReadError` (13),
  `AgentPageActionError` (16) = **39 cases**, enumerated by a test. Unknown → `unknown`.

**Files**

| # | File | Change |
|---|---|---|
| 1 | `Sources/AgentSurface/MCPToolWire.swift` | `result`/`boundedLine` (`:8-34`) gain `structuredContent` |
| 2 | `Sources/AgentSurface/MCPServer.swift` | catch block (`:270-281`) builds the structured error |
| 3 | `Sources/AgentSurface/AgentSurfaceHost.swift` | `outcome(for:)` (`:2375-2383`) derives `retryable`/`denied`; it already type-casts |
| 4 | `Sources/BaseKit/AgentPageActing.swift` | `code`/`retryable`/`hint` for 16 cases (`:70-153`) |
| 5 | `Sources/BaseKit/AgentPageReading.swift` | same for 13 cases (`:115-189`) |
| 6 | `Sources/AgentSurface/AgentSurfaceHost.swift` | `ToolCallError` (8, `:29-64`) |
| 7 | `Sources/AgentSurface/PolicyEngine.swift` | `PolicyDenial` (2, `:108`) |

**Tests**

- One enumerating test per type, asserting code + retryable for every case (39 assertions).
- Wire test in `MCPProtocolTests` style: `isError == true`, prose in text, code in
  `structuredContent`.
- A test that an unmapped error falls back to `unknown` rather than leaking a Swift type name.

**Traps**

- These are **tool outcomes, not JSON-RPC errors**. Do not add `JSONRPCErrorCode` cases.
- The oversized-reply path (`MCPToolWire.swift:29-31`) stringifies without a code — give it one.
- `retryable` must be per-case, not per-type: `timedOut` is retryable, `foreignItem` is not.

---

## W0-4 · I1a — fixtures

**Contract** (DEC-15)

- `mktemp` dir + `python3 -m http.server --bind 127.0.0.1 <ephemeral>`, copied from
  `scripts/field-smoke.sh:60-70`. Loopback HTTP only.
- Three pages: `menu.html` (`<details>`/`<summary>` with 5 items), `table.html` (1 000 data rows +
  `<tfoot>`), `form.html` (reuse `hillclimb/fixture/index.html` if it fits).
- Static; no JS postback unless C5 is under test.
- New smoke `scripts/run-smoke.sh`, added to `local-smoke.sh:28`.

**Files:** new `scripts/fixtures/` (or generate in-script), `scripts/run-smoke.sh`,
`scripts/local-smoke.sh:28`.

**Traps:** the in-app drivers refuse anything that is not `127.0.0.1` with an explicit port and an
exact path (`DownloadSmoke.swift:25-28`, `CooperationSmoke.swift:20-22`) — a new driver must relax
those constants deliberately.

---

## W1-1 · C1 — `grep_page`

**Contract** (WS-L1)

- Literal search over rendered text. `max_matches` 1…50, default 20. Optional `frame_id`.
- Returns `{matches:[{before, match, after}], total, truncated}`. Context bounded.
- `output: "inline" | "file"`; file form returns `{path, bytes, truncated}` under
  `<support>/agent-out/<session>/`, `0600`, deleted on session end + orphan sweep.
- **Literal only in V1.** No regex — ReDoS is a real risk and the plan defers it.

**Files:** new `grepPageScript` in `CefInjectedScripts` + new sentinel + relay (mirror
`CefElementHandlesRelay.swift:14-41`); `CefEngineTab` request method (`:246-288` pattern) + sentinel in
the array (`:885-895`) and a `case` (`:898-938`); `EngineGrepReport`; `AgentPageReading` requirement +
default; `BrowserController` seam impl; `AgentSurfaceHost` case; `BrowserSnapshot` payload;
`ToolCatalog` descriptor (`acting`, `read:page`) + validate + constants; `PolicyEngine` mapping.

**Tests:** script test in JavaScriptCore with a fake DOM (`CefElementActionabilityTests.swift:12-63`
idiom); report parse tests (XCTest, literal JSON); cap and truncation tests; spillover lifetime test
(no file survives its session).

**Trap:** a 100 KB page must not be returned to do the search — the search runs page-side.

---

## W1-2 · C2 — `get_page_text` cursor

**Contract** (DEC-22)

- `offset` (default 0) + `next_offset` + the `mutation_gen` the offset was computed against.
- A read whose token is stale is refused with the current offset and token.
- No UTF-8 split: reuse `capByBytes` (`EngineTab.swift:709-722`) — do not write a second cutter.
- Exact fit is not truncation (assert it, `EnginePageTextReportTests.swift:76-81`).

**Files (corrected after C2 — the original four-file map was wrong):** `reportScript` gains `offset` +
`expectedMutationGen` and emits the four-field header (`CefInjectedScripts.swift`); `EnginePageText`
and `EnginePageTextReport` (four-split frame, `Status`, cursor arithmetic) in `EngineTab.swift`;
`CefEngineTab.requestPageText` (the **only** caller of `reportScript` — without it the offset never
reaches the page); `CefPageTextRelay.expect` (the delivery transform **rebuilds** the report, so it
drops new header fields unless updated); `AgentPageText` + the `agentPageText` requirement
(`AgentPageReading.swift` — the seam the cursor must cross, and a protocol requirement cannot carry a
default argument); `BrowserController` (the only production conformer that owns the tab, the scope
checks and the document-version race check); `WindowRegistryAgentSeams` (forwards);
`ToolCatalog` schema + validate; `AgentSurfaceHost` dispatch + note; `BrowserSnapshot.pageText`.

**Lesson for the remaining rows:** a slice that crosses the engine seam cannot be specified by its two
endpoints. The spec named the script and the payload and missed the protocol, the conformer, the relay
and the caller — five files whose omission turned one slice into three authorisation rounds. The test
doubles (`FakeEngine`, `FakePage`, `FakeOutlinePage`, `SlowPageReader`, `Browser`, `FakeTablePage`,
`DefaultTab`) conform through a default that **refuses** a cursor rather than reading from 0, so they
needed no edits — but that is a property of the design, not something the map can be trusted to imply.

**Trap:** the existing frame is `<sentinel><nonce>:<totalBytes>:<text>` and splits at the first colon
only (`EngineConsoleReport.swift:41-54`). Adding fields must not introduce a colon before the body.

---

## W1-3 · C3 — `read_table` (100 rows)

**Contract**

- `tab_id`, optional `selector`, optional `row_selector`, `offset`, `limit` (1…500, default 100),
  optional `frame_id`, `include_row_handles`.
- Headers from `thead th` (fallback: first row's `th`). **`tfoot` excluded** — and more generally, a
  row is a `tr` whose parent is the same `tbody`, which is the real fix for FIELD-NOTES-12 §4.
- Returns `{headers, rows:[[cell]], row_count, next_offset, mutation_gen, truncated}`.
- Boundary rule: a partial row is **never** returned as a whole row; `next_offset` always lands on a
  row start.
- `rowspan`/`colspan` returned as integers per cell; a span crossing the boundary is returned with the
  row that starts it.
- Row handles, when requested, get the same `frameID` stamping as `requestElementHandles`
  (`CefEngineTab.swift:276-287`) or clicks will not re-enter the right frame.

**Files:** new `EngineTable`/`EngineTableReport`/`EngineTableQuery`/`EngineTableRead` (mirror
`EngineElementHandles` `:970-1121`); `tableScript` + sentinel + relay; `CefEngineTab.requestTable`;
`EngineTab` requirement + default; `AgentPageReading.agentPageTable` + default; `BrowserController`
seam impl (copy the 15-line preamble at `:4811-4852`); `AgentSurfaceHost` case + `readTable`;
`BrowserSnapshot.table`; `ToolCatalog` (`acting`, `read:page`, per DEC-19); `PolicyEngine`;
`FakeEngine` fixture.

**Tests:** JSCore script test for `tfoot` exclusion, header detection, span preservation, exact
boundary; report parse tests; seam tests against `FakeEngine` (`PageReadTests.swift` idiom); a
1 000-row fixture read in 10 calls with no dropped row.

**Traps**

- `AgentPageReadError` has **no** "not a table" case (`:115-189`). Add one; do not reuse
  `noSuchField`.
- No JSON-bodied read enforces a byte cap today. C4's cap must be applied where the DOM is walked, not
  in transit (`AgentPageReading.swift:403-411`).
- `pageReadTimeout` is a single 5 s constant (`AgentSurfaceHost.swift:1959`). C4's target is < 2 s;
  decide whether a table read gets 5 s or a larger budget like `fullPageCaptureTimeout` (`:1962`).

---

## W1-4 · D1 — custom pane width

**Contract** (DEC-6/16/17/24)

- Persist `ContentPane.customWidth: Double?`; `decodeIfPresent`; `nil` = preset.
- `set_pane_width` keeps `width` (enum) and gains a **separate** `width_px` integer 320…2400.
- One accessor `ContentPane.viewportWidth = customWidth ?? widthMode.fixedWidth`; the **only** render
  input becomes `BrowserRootView.swift:319`.
- Out-of-range refused. Schema 6 → 7 with `case 6:` + `migrateV6`.
- Agent-only: `CommandCatalog` help/keywords unchanged; cycling clears `customWidth`.

**Files** (27 touch points, from the D1 lane): `Window.swift:28-35, 38-45, 52-59, 69-93, 104-110`;
`BrowserRootView.swift:319`; `BrowserController.swift:2708-2714, 2720-2728, 4253-4264`;
`AgentTabObservation.swift:88-98`; `AgentActionPerforming.swift:95`;
`WindowRegistryAgentSeams.swift:129-134`; `ToolCatalog.swift:423-429, 1012-1014, 1628-1643`;
`AgentSurfaceHost.swift:1825-1833`; `BrowserSnapshot.swift:484, 617-629, 1271-1281`;
`WorkspaceStore.swift:44-46, 72-97` (+ `migrateV6`).

**Tests:** `PaneLayoutTests.swift:225` (schema 7) + a new v6-migration test + a custom-width round
trip; `ToolCatalogTests.swift:648-657`; `AgentConversationTests.swift:543-556`;
`BrowserSnapshotTests.swift:491`; `SpaceSwitchingTests.swift:110-111`;
`PaneContextMenuTests.swift:78-81`; five fake performers.

**Traps:** the three exhaustive switches are **not** compile-checked by an additive field — nothing
forces `label`/`next`/`fixedWidth` to be updated. Two independent gates on the width argument. An
overload of `agentSetPaneWidth` is invisible to `AgentVerbSurfaceTests.swift:24-31`.

---

## W1-5 · D2 — `in_viewport` / `is_clipped`

**Contract** (WS-R2)

- Every element in `get_element_handles` and `get_dom_outline` reports `in_viewport: bool`,
  `is_clipped: bool`, plus the viewport size once per result.
- `is_clipped` = the element's box is not fully inside the viewport rect.
- v1 is **viewport intersection only** — a scrolled-out ancestor inside an inner scroll container is
  not modelled. Say so in the note; do not imply full clipping analysis.

**Files:** `elementHelpersJS` gains viewport size + two booleans (`CefInjectedScripts.swift:263-267`,
report shape `:547-551`); `EngineElementHandles.Element` (`EngineTab.swift:972-1019`);
`BrowserSnapshot` element payload (`:779-793`) + outline payload; `get_element_handles` /
`get_dom_outline` schemas unchanged.

**Tests:** JSCore script test with a viewport smaller than the element; payload key tests
(`BrowserSnapshotTests.swift` asserts key sets).

**Trap:** `boxOf` returns CSS px and is converted by `CefViewportCoordinates.native`
(`CefViewportCoordinates.swift:38-46`); compare in **one** coordinate space, not two.

---

## W1-6 · E1 — reserved CLI slot

**Not recon-verified.** `AgentSessions.swift` contains no capacity constant and no lane inspected the
client table. The contract is known (WS-U1): with four idle harness clients connected, `crab exec`
succeeds without `--reclaim`; `crab status` shows `clients: n/4` with names and ages and names the
reserved slot; the reserved session has **no extra capability**.

**Do not start this row from this document.** One recon pass must answer: where clients are
registered, where the cap is enforced, how a slot is reserved, and how `crab status` renders the
count. Everything else in W1 is ready.

---

## Gate checklist per wave

**W0** — `./scripts/check.sh` green; then, run by the orchestrator (DEC-27):

1. `scripts/run-smoke.sh` — menu fixture, one run, item clicked.
2. A `click` returns `call_id` + `outcome` + `change`; `diff:"none"` returns no `change`.
3. Every error case returns a code in `structuredContent`.
4. `crab run --steps '…'` audited end to end.
5. The union test enumerates the whole catalogue.

**W1** — same gate, plus: 100 KB searched without returning it; 100 KB text reconstructs across calls;
1 000 rows in 10 calls; 489 px clips the ⋮ and 900 does not; a clipped element is diagnosable without
a screenshot; `crab exec` succeeds with four idle clients.

---

## Dispatch order

`I1a → FND-1 → FND-2 → G1` (W0), then `D1`, `C3`, `C2`, `C1`, `D2` in parallel (W1), then `E1` after
its recon pass.

I1a first because FND-1's smoke needs a page. FND-1 before FND-2 because the diff envelope rides the
`run` result. G1 last in W0 because it touches the same `MCPServer`/`MCPToolWire` as FND-2's envelope.
