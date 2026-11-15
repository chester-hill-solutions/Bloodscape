# Browser-agent decisions — review 2026-11-09

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Dated decision rationale and slice specifications. Current baseline and scheduling live in the canonical plan. Historical Print/PDF/Find kit limitations below must be read against the relevant product or isolated CEF 150 version; they are not current implementation claims.

**Provenance:** `AGENT-SURFACE.md` locked decisions + field evidence (`FIELD-NOTES*.md`,
`HANDOVER.md`, `PIPELINE.md`) + external benchmark landscape (`evals/BENCHMARKS.md`), read 2026-11-09.
**Rule kept:** decisions are judged with the clarity available at decision time. What follows
changes only where new measurement (live browser, smoke, benchmark head-to-head) makes a
narrow extension safe — it does not relitigate decisions that were right with the information then on the table.

Companion: `evals/BENCHMARKS.md §5` (predictable fails, priority table) and `PIPELINE.md` slices
S31–S37 (what this queues). This note changes **no contract**; each slice updates `AGENT-SURFACE.md`
in the same commit per `PIPELINE.md` rule 2.

## 1. Locked four — kept

| # | Decision (as written) | Why it stands now | Outward consequence |
|---|---|---|---|
| 1 | Local agents only; page never a principal, no WebMCP | Field sessions needed no remote principal; remote is where the key-to-every-login risk lives. | `AgentSurface` stays a capability broker, not thin RPC. |
| 2 | Windowed rendering first, off-screen later swap | Windowed forced the `type_text` route correction: CEF `SendKeyEvent` never reached the windowed renderer; `NSEvent` via `window.sendEvent(_:)` types with full trusted sequence. Off-screen would reopen that route. Seam keeps it a backend swap. | Keep for product; headless CI is a swap, not a rewrite. |
| 3 | Tier 1 stdio + Tier 2 loopback in v1; Tier 3 deferred indefinitely | No community benchmark needs remote; loopback-only + token was verified with raw requests. | Benchmarks run local; cloud lanes (Browserbase) are comparators, not ports. |
| 4 | Dedicated agent profile by default; person profile only by explicit per-session escalation | Isolation measured both ways. The gap is *lifetime* (in-memory ephemeral), not dedication. | Keep default; change is opt-in persistence (S35), never sharing. |

No locked decision is reversed. What changes below is narrowing within them.

## 2. Keep despite benchmark pressure

Changing these would buy benchmark points by spending the properties that make the browser worth driving:

- **No generic `execute_javascript`.** Session 5 proved two narrow verbs (`get_field`/`set_field`)
  moved a VAN task off CDP. Fixed scripts + nonce + digest are why `set_field` is not “JS by another name”.
  Agents that fallback to JS must be adapted to page verbs, not given a script engine.
- **DOM-derived handles, no second AX list.** CEF AX is unreachable in the kit; a CDP-AX verb
  answers only when CDP is opted in — “a verb that answers only when an opt-in is on fails for everyone who did not opt in”.
- **Refuse rather than fake:** load vocab `settled\|loading` only (richer states → `unavailable`),
  find-in-page with no match count (kit exposes no callback), no `is_audible` field (kit has mute, not playing),
  Print/PDF absent (`[kit]`), navigation-level blocking only (kit leaves `get_resource_request_handler` unset).
- **No `file:`/`javascript:` nav, person-owned surfaces cancel-only, interactive CAPTCHA untouched, `ask_user` blocks.**
  These are the boundary. Headless harnesses will score them `blocked`, not `failed` (CuP discipline,
  `evals/BENCHMARKS.md §3`).
- **One registry / one mutation path, provenance on the envelope, CDP off-by-default.** The CDP bet
  was confirmed on Google Sheets (`connectOverCDP`, persistent cookies, real `isTrusted` paste);
  the exposure incident is why off stays off.

## 3. Change now — narrow extensions the evidence already justifies

| Change (slice) | Evidence | Effect |
|---|---|---|
| **Provenance scalar → scalar + set** (S32) | `INTERACTION-SURFACE-PLAN D9`: scalar cannot express incomparable classes (`appState` + `pageContent`). Additive `provenanceClasses` beside scalar preserves wire compat. | Judge/human can see trusted address + untrusted text separately; no behavior widened. |
| **CDP session-target enforcement** (S33) | `Target.createTarget` bypasses `ensureBackgroundHost()` → foreground CEF windows (`ROADMAP M4`). `newPage()` throws zero-target *and* with-target (`FIELD-NOTES-2 F5`). Doc promises hidden-host birth. | Closes enforcement gap; unblocks Tier 2A (CDP lane) on contact. |
| **Persistent dedicated agent profile via launch flag** (S35) | “Remember agent sign-ins” exists as Settings opt-in (`README`), but no harness flag. In-memory default is why WebArena GitLab / WebBench write tasks fail before the agent plans. | Dedicated + isolated stays; lifetime becomes opt-in persistent for evals. Personal cookies still never copied. |
| **Upload from agent's own out-dir + download read-back** (S34) | `upload_file` = person inbox only, filename not path, ≤1 MiB. `list_downloads` metadata-only. Download→re-upload roundtrip impossible. | Allow files the session itself wrote (`screenshot file`, `grep file`) under the same cap + `upload:file` grant. No arbitrary path read. |
| **`select_option` accumulate mode** (S36) | Today replaces multi-select (documented). Multi-filter GitLab/ServiceNow tasks. | Beside replace, not instead of it. |
| **Adapters, not product lies** (S37) | Load vocab, coordinate spaces (CSS vs native, frame-local, full-page `y`), paging caps (32 KiB / 1k handles / 500 rows / 50 grep) are all honest. | Ship published mapping + `run` batching pattern; score `blocked` where boundary refuses. |

## 4. Change next — sequenced, not blocked

| Change (slice) | Why now plausible but not P0 |
|---|---|
| **Bounded `drag` + standalone `hover` through the same actionability predicates** (S31) | Maps/sliders/reorder/hover-menus are the top missing primitives. Real input, so provenance unchanged. Needs careful predicate reuse; not a prerequisite for READ tasks. |
| **Permission prompt UI** (already `PIPELINE S23`) | Camera/mic/geo plumbed, UI missing. Blocks “near me”. Trust surface; design, not harness hack. |
| **Network inspector** | Genuinely `[kit]`-absent; a CDP-only verb would reintroduce opt-in-gating. Document lane split; do not fake. |
| **Bookmarks / space / profile / batch / undo / `get_selection` verbs** | Roadmap-claimed, low page-benchmark frequency. Add only behind a browser-orchestration suite that exercises them. |

## 5. Already changed correctly — do not re-litigate

- `type_text` route: `SendKeyEvent` → `NSEvent` after six content hypotheses eliminated by live measurement.
- `navigate:file` generalized from one tool name to *any* `file:` destination after a live `open_tab` hole.
- Holder-naming / lease / `crab doctor` reclaim (WS-G): from invisible single-tenant refusal to named, reclaimable contention.
- `close_tab` last-pane rule narrowed to the displayed space after agent tabs were found unclosable.

The pattern in all four is the same: the pre-change doc named its uncertainty, the change was measured, the row was deleted. New slices above follow the same rule: name the carrier, name the gate, delete the ledger row when it lands.

## 6. Scoring rule that follows from this review

Count intentional refusals as `blocked`, not `failed`:

- `file:` / `javascript:` refusals, interactive CAPTCHA, person-owned file/HTTP-auth/permission surfaces,
  `ask_user`/`request_permission` stalls in a headless harness, password/file field refusals, Print/PDF `[kit]`.

Otherwise nominal success understates the page agent by exactly its safety share (ST-WebAgentBench
CuP < 2/3 nominal). `evals/BENCHMARKS.md §5` lists the `blocked` set; `run.json` must carry it.

## 7. Stop-conditions for the slices above

- If a verb needs a generic script engine to work (hooks, `execute_javascript`, framework scope writes),
  it does not enter the catalogue as that verb — it enters as the narrowest field/handle verb that covers the measured case, or it stays unimplemented.
- If a product change widens `read:page` / `act:page` reach beyond the agent's own space/profile, it is a boundary slice with its own review row, not a bench fix.
- If a benchmark adapter would have to guess a load state, coordinate space, or handle liveness, the adapter is wrong — publish the mapping or refuse the call.
