# Engineering breakdown — agent-surface plan

> **Authority update (2026-11-18):** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. This is a historical proposal; its slices and IDs are contract/evidence references, not a queue.

Status: **proposal for team review, 2026-11-02.** Source: [`browseros-learnings.md`](browseros-learnings.md)
(WS-J … WS-Y). This note does not replace that plan; it turns it into independently-grabbable slices
with owners, dependencies, demos and a sprint shape.

**CHS-first check:** the only storage dependency in this plan is **Stow-s3**, a Chester Hill
Solutions product (`~/WebProjects/stow`, Apache-2.0). No external S3 service, client or hosted
storage is proposed. For the fixture site, use a CHS package first
(`~/WebProjects/chester-hill-solutions/packages/http` or `scriptkit`) before adding a test server
framework; a static file server from the repo's own scripts is the fallback. Any new dependency
needs a one-line reason in the PR.

---

## 1. How to read this

The plan is organized by **outcome**, not by layer. Every slice below is a **tracer bullet**: it cuts
through schema → host/policy → engine/page → CLI/UI → tests → docs, and it ends in something you can
demo in under five minutes. A slice that only lands a schema or only lands a UI is not a slice; it is
a task inside one.

Two slice types:

- **AFK** — an agent or engineer can implement and merge it without a human decision.
- **HITL** — needs a product, security or release decision before code (e.g. notarization
  credentials, recording posture).

Sizes: **S** ≤ 2 days, **M** 3–5, **L** 6–10, **XL** > 10 (one engineer, including tests).

---

## 2. Team topology

### Default: four engineers + shared release owner

| Track | Owner | Epics | Owns (primary files) |
|---|---|---|---|
| **1. Agent runtime** | Engineer A | A (compose), B (verify), G (observability) | `Sources/AgentSurface/{ToolCatalog,AgentSurfaceHost,PolicyEngine,AuditLog}.swift`, `Sources/BaseKit/AgentActionPerforming.swift` |
| **2. Read and address** | Engineer B | C (read cheaply), F (addressability) | `Sources/BaseKit/AgentPageReading.swift`, `Sources/AgentSurface/BrowserSnapshot.swift`, CEF page scripts, the `BrowserController` read extension |
| **3. Trust and lifecycle** | Engineer C | D (truthful controls), E (capacity/lifecycle), I (adversarial corpus) | `BrowserController` agent seams, `AgentSessions.swift`, `WorkspaceStore.swift`, `scripts/*smoke.sh`, `Tests/` |
| **4. Product and release** | Engineer D | H (onboarding/legibility), J (release/artifacts) | `Sources/Features/Agent*.swift`, `Sources/CrabCLI*`, `scripts/release.sh`, `SIGNING.md` |
| **Release/notarization** | Repo owner (0.5) | J1 | Developer ID, notary profile, clean-Mac verification |

### Three-engineer variant

Merge Track 3 into Tracks 1 and 2 (runtime takes D; read takes E), keep Track 4. Release stays with
the repo owner. Cut H4/H5/H9, F4, I2/I4, W4 and P4/P5 first (§9).

### Two-engineer variant

Run the tracks **sequentially** in this order: Agent runtime → Read/address → Trust/lifecycle →
Product/release. The plan still works; the timeline roughly doubles. Do not parallelize policy and
audit changes across two people.

---

## 3. Dependency spine

```
FND-1 (run skeleton) ── A1 ── A2 ── A3
FND-2 (result envelope) ─ B1 ── B2 ── B3 ── B4 ── B5
C1 (grep) ── C2 (text cursor)
C3 (read_table 100) ── C4 (read_table 500) ── C5 (content quiet) ── C6 (file output)
C7 (row boundary) depends on C3
D1..D7 independent (D3 before F1)
E1 (CLI slot) ── E2 (idle lease); E3 independent; E4 ── E5
F1 (ElementKey) ── F2 (re-render) ── F3 (shadow/frames) ── F4 (widgets)
G1 (typed errors) ── G2 (trace) ── G3 (build identity); G4 independent
H1 (skill) ── H2 (installer) ── H3/H4 (board) ── H5 (verify); H6/H7; H8 ── H9
I1 (fixtures) ── I2 (traces) / I3 (adversarial); I4 after G3
J1 (notarize) ── J2 (dmg/brew) ── J3 (Stow origin); J4 after S0; J5 post-release
```

The critical path is **FND-1 → A1 → A2 → A3** and **FND-2 → B1 → B2 → B3**. If those slip, the
field-note classes slip with them.

---

## 4. Slice catalogue

Each row is one ticket. "Demo" is what you show at review; if you cannot show it, the slice is not
done.

### Epic 0 — Foundations (both AFK)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| FND-1 | `run` skeleton: one step, schema → host → CLI → audit → test | AFK | — | `crab run --steps '[{"tool":"open_tab","arguments":{"url":"…"}}]'` opens a tab and audits one envelope + one step | M |
| FND-2 | Result envelope: `change` + `outcome` + `call_id` on `click` | AFK | — | A click returns a bounded diff, a `verified` level and a trace id | M |

### Epic A — Compose (WS-J)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| A1 | Multi-step `run` + `$ref` on a `<details>` menu fixture | AFK | FND-1 | Menu opens and an item is clicked in one call; six one-shot calls fail | L |
| A2 | `run` policy union + read-only refusal before dispatch | AFK | A1 | A read-only session is refused a run containing `navigate`; a run of reads succeeds | M |
| A3 | `run` audit envelope + activity row + `crab run` + skill entry | AFK | A2 | Trace shows the envelope and each step; the skill teaches when to use `run` | M |

### Epic B — Verify (WS-K/V)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| B1 | Diff on `click`: `change.added` includes menu items and handles | AFK | FND-2 | A click that opens a menu returns its items; `document_changed` sets `handles_stale` | M |
| B2 | Diff on `type_text`/`fill`/`select_option` + caps | AFK | B1 | A form fill returns a 4 kB-capped diff; `diff:"none"` does no reads | M |
| B3 | Stale-handle signal after a document change | AFK | B1 | A pre-change handle is refused with the current candidate | S |
| B4 | `expect` postconditions on `click`/`navigate` | AFK | B1, C5 | A click that does not change the URL fails with the observed URL | M |
| B5 | No-op detection + hint (`no_observable_effect`) | AFK | B1, B4 | A disabled button and a stale coordinate each fail with a cause | M |
| B6 | `explain_last_action` + `scripts/no-op-smoke.sh` | AFK | B5 | The last call's outcome, evidence, diff and elapsed are readable | S |

### Epic C — Read cheaply (WS-L/T)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| C1 | `grep_page` literal + file output | AFK | — | A 100 KB page is searched without returning it; a large match set becomes a path | M |
| C2 | `get_page_text` offset/`next_offset` | AFK | — | A 100 KB page reconstructs exactly across calls; no UTF-8 split | M |
| C3 | `read_table` 100 rows: headers, `tfoot` excluded, row boundary | AFK | — | A 1,000-row table reads in 10 calls with no dropped row | L |
| C4 | `read_table` 500 rows + byte cap + `next_offset` | AFK | C3 | A 500-row read is under 2 s / 256 KB; the cap cuts on a row | M |
| C5 | `wait_for_content_quiet` + `wait_for_rows` | AFK | — | A postback is not read as settled until the body is quiet | M |
| C6 | Screenshot file output + spillover for text/DOM | AFK | C1 | A screenshot returns a path, not base64; the file is gone after the session | M |
| C7 | Row-boundary reporting on `get_element_handles` | AFK | C3 | A row-shaped read reports `rows_complete`/`next_row_offset` | S |

### Epic D — Truthful controls (WS-R)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| D1 | Custom pane width (320–2400) + `width_px` | AFK | — | At 489 px the ⋮ is clipped; at 900 it is not; the width survives relaunch | M |
| D2 | `in_viewport` / `is_clipped` on element reads | AFK | — | The clipped ⋮ is diagnosable without a screenshot | M |
| D3 | `href` + `data_id` on handles and outline | AFK | — | A Drive row exposes its file id; no clipboard round trip | M |
| D4 | Canvas-rendered signal on text/distilled reads | AFK | — | A Docs tab reads `text_source:"canvas"` with an export hint | M |
| D5 | `press_key` modifiers/focus truthfulness + `focus` | AFK | — | Every advertised modifier is accepted or unadvertised; a row can be focused without a click | M |
| D6 | `crab exec --json` one object + `--data` | AFK | — | `jq -r .data` works; `--json-legacy` keeps old scripts alive | S |
| D7 | Stale-bundle/toolset hash + read retry | AFK | — | A stale CLI is refused once with the fix; a read retries once; a write never retries | M |

### Epic E — Capacity and lifecycle (WS-U)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| E1 | Reserved CLI slot + `clients: n/4` status | AFK | — | `crab exec` succeeds with four idle harness clients | M |
| E2 | Opt-in `--idle-timeout` | AFK | E1 | An idle client closes; an in-flight client is never evicted | M |
| E3 | Read authority lease (`stale_authority` instead of abort) | AFK | — | A focus change during `get_page_text` returns data with a stale flag; a write still aborts | M |
| E4 | `close_tabs(filter)` + teardown budget | AFK | — | 12 heavy tabs close in one call; the app keeps answering | M |
| E5 | Ephemeral agent tabs + restore filtering | AFK | — | A relaunch restores no agent tab and does restore a kept one | M |

### Epic F — Addressability (WS-W)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| F1 | `ElementKey` + synthesized selector on handles/outline | AFK | D3 | Two identical buttons are distinguishable; `click` accepts handle/selector/key | L |
| F2 | Re-render stability + stale-key candidate | AFK | F1 | A key survives a re-render; a stale key is refused with a candidate | M |
| F3 | Shadow DOM + frame paths | AFK | F1 | A shadow button and a cross-origin OOPIF are addressable | M |
| F4 | Rich widgets: hover, context menu, drag, autocomplete, date, check | AFK | F1, B1 | Each returns an outcome; an unsupported widget is refused | L |

### Epic G — Observability (WS-X)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| G1 | Typed errors with `retryable`/`hint` | AFK | — | Every error case has a code; unknown is `unknown` | M |
| G2 | `call_id` + `crab trace` + `explain_last_action` | AFK | G1 | A denied call is traceable with policy, target and timings | M |
| G3 | Build identity: version/build/toolset/pid/started | AFK | D7 | A stale app/CLI is refused with the fix; `doctor` names all three | M |
| G4 | Event completeness: shared/takeover/reclaim/download/document/focus/request | AFK | — | A shared tab's takeover is visible on the stream | M |

### Epic H — Onboarding and legibility (WS-N/O/P)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| H1 | `SKILL.md` + tool-name gate against `ToolCatalog` | AFK | A1, C3 | An agent given only the skill completes the menu and table tasks | M |
| H2 | `crab skill install` + per-client dirs | AFK | H1 | One command installs the skill; a modified file gets a `.bak` | M |
| H3 | One-click board: Claude Code + Codex | AFK | H2 | One click writes a valid config; a second write is idempotent | M |
| H4 | One-click board: Cursor, VS Code, Zed, OpenCode | AFK | H3 | Each client's golden config passes; unknown keys survive | L |
| H5 | Connection verification from `clientInfo` | AFK | H3 | A row flips to Connected only on a real `initialize` | M |
| H6 | `ask_user` kinds + `resume_hint` + attention | AFK | — | A login ask surfaces and requests attention when inactive | S |
| H7 | Takeover / hand-back | AFK | H6 | Take over focuses the agent tab, pauses, and hands back | M |
| H8 | `name_session` + cockpit tile | AFK | — | The new tab shows a label and origin, not a title or full URL | M |
| H9 | Session timeline (recording only if DEC-B3b) | HITL | H8, DEC-B3 | A person can answer "what did it do?" without a log | M/L |

### Epic I — Adversarial corpus and evaluation (WS-Y)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| I1 | Local fixture site (injection, exfiltration, huge DOM, widgets) | AFK | — | The fixture site serves every class deterministically | L |
| I2 | Golden traces + calls/tokens budgets | AFK | I1, G2 | A fixture's calls/outcomes/tokens are within budget; >20% drift fails | M |
| I3 | Adversarial assertions | AFK | I1 | Injection is data; `file://`/localhost, cross-profile, clipboard, credentials, upload are refused | M |
| I4 | Version fingerprint | AFK | G3 | A stale bundle fails the suite with the fix | S |

### Epic J — Release and artifacts (WS-Q/S)

| ID | Slice | Type | Blocked by | Demo | Size |
|---|---|---|---|---|---|
| J1 | Notarized artifact (Developer ID + notary profile) | HITL | Repo owner | `spctl -a -vv` accepts on a clean Mac | M |
| J2 | DMG + brew cask | AFK | J1 | `brew install --cask crabscape` on a clean account | M |
| J3 | Stow release origin + `If-Match` manifest | AFK | J1, J2 | The DMG/manifest are served over HTTPS with a static fallback | M |
| J4 | Stow binary bundle + `ToolArtifactStore` seam | AFK | S0, C6 | The artifact contract passes against local and the workspace store; a missing binary falls back | L |
| J5 | Team archive (post-M4) | HITL | DEC-B3/B6 | An explicit export produces a verified portable bundle | M |

---

## 5. Sprint plan (two-week sprints)

| Sprint | Weeks | Runtime (A/B/G) | Read/Address (C/F) | Trust/Lifecycle (D/E/I) | Product/Release (H/J) |
|---|---|---|---|---|---|
| **0** | 1–2 | FND-1, FND-2 | C1, C3 | D1, D2, E1 | Decisions DEC-B1…B15 |
| **1** | 3–4 | A1, A2 | C2, C4 | D3, D4, E3 | — |
| **2** | 5–6 | A3, B1 | C5, C6 | D5, D6 | — |
| **3** | 7–8 | B2, B3 | C7, F1 | D7, E4, E5 | — |
| **4** | 9–10 | B4, B5, G1 | F2, F3 | I1 | H1, H2 |
| **5** | 11–12 | B6, G2 | F4 | I2, I3 | H3, H4, H5 |
| **6** | 13–14 | G3, G4 | — | I4 | H6, H7, H8, J1, J2 |
| **7** | 15–16 | — | — | Hardening | H9, J3, J4 |
| **Buffer** | 17 | — | — | Regression, field walk | J5, release |

**Why this order:** Sprint 0 makes the result envelope and the two read primitives real; every later
slice builds on them. A/B/G share `ToolCatalog`/`Host`, so they are one owner. C/F share the page
read seam, so they are one owner. D/E/I share the controller and test surface. H/J are the only
tracks that touch user-facing UI and release scripts.

**Parallelism guard:** `ToolCatalog.swift` is the hot file. Only Track 1 edits it in a sprint that
also has Track 2/3 slices; Track 2/3 send the schema change as a reviewed patch or a paired commit.
`BrowserController.swift` is the second hot file: Track 2 owns the read extension, Track 3 owns the
action/authority extension; they must not edit the same extension in the same sprint.

---

## 6. First two sprints, concretely

If the team starts Monday, this is the shippable set:

**Sprint 0**

1. **FND-1** — one-step `run` end to end. Demo: open a tab through `crab run`.
2. **FND-2** — `change`/`outcome`/`call_id` on `click`. Demo: a click returns a diff and a trace id.
3. **C1** — `grep_page`. Demo: search 100 KB without returning it.
4. **C3** — `read_table` 100 rows. Demo: 1,000 rows in 10 calls, no dropped row.
5. **D1** — custom pane width. Demo: 489 px clips the ⋮; 900 does not.
6. **D2** — `in_viewport`/`is_clipped`. Demo: clipping is visible without a screenshot.
7. **E1** — reserved CLI slot. Demo: `crab exec` with four idle clients.

**Sprint 1**

1. **A1** — multi-step `run` + `$ref` on the menu fixture. Demo: FIELD-NOTES-11 in one call.
2. **A2** — `run` policy union + read-only refusal. Demo: a read-only run is refused before dispatch.
3. **C2** — text cursor. Demo: 100 KB reconstructs across calls.
4. **C4** — `read_table` 500 rows. Demo: < 2 s, row-boundary cap.
5. **D3** — `href`/`data_id`. Demo: Drive file id without the clipboard.
6. **D4** — canvas signal. Demo: Docs reads `canvas`, not toolbar-as-body.
7. **E3** — read authority lease. Demo: focus change does not cancel a read.

Every one of those is demoable. If a slice is not demoable at the end of the sprint, split it or cut
it; do not carry a horizontal half.

---

## 7. Definition of done (per slice)

- [ ] Tool schema, validation and capability mapping (if it is a tool).
- [ ] Policy/audit path covered; a denial is audited.
- [ ] Unit tests for the new type and the failure cases.
- [ ] One live smoke script (or an extension of an existing one).
- [ ] `RELEASE-THREAT-MODEL.md` names any new tool, route, file or env var.
- [ ] CLI + skill/docs updated (the skill is checked against `ToolCatalog`).
- [ ] A demo recorded in the ticket (log, gif or 3-step repro).
- [ ] `./scripts/check.sh` green; README test count updated from the executed total.
- [ ] For reads: byte/row cap, truncation and provenance are explicit.
- [ ] For actions: `outcome`/`expect` and a no-op test.
- [ ] For UI: the default tile is content-free; page content is revealed only on request.

---

## 8. Integration cadence

- **Trunk-based.** Short-lived branches; no long-lived workstream branches. The `unimplemented`
  ledger can hide a tool until its slice is complete.
- **One gate.** `./scripts/check.sh` on every PR, plus the slice's smoke. A failing smoke is a
  blocker, not a note.
- **Weekly demo.** One slice per track, five minutes each. If a track has nothing to show, it is
  horizontal and needs re-slicing.
- **Seam review.** Any change to `PolicyEngine`, `AuditLog`, `SessionGrant` or `AgentSessions` needs
  a second reviewer from another track. These are the boundary; they do not move quietly.
- **Field day every third sprint.** One engineer drives a real task with the bundled CLI, writes a
  field note, and the team turns the top finding into the next slice. This is how the corpus grows
  without guessing.

---

## 9. Cut list (if the team is smaller or the date is fixed)

Cut in this order; each cut removes a class, so say so in the release note.

1. **H9/P4/P5** — timeline/replay. Keep the cockpit and activity list.
2. **F4** — rich widgets. Keep F1–F3 (identity, re-render, shadow/frames).
3. **I2/I4** — golden traces and version fingerprint. Keep I1/I3 (fixtures + adversarial assertions).
4. **H4/H5** — remaining one-click clients. Keep Claude Code + Codex; the rest stay copy-paste.
5. **J4** — Stow artifact backend. Keep J3 (release origin); artifacts stay local.
6. **J5** — team archive. Post-release.
7. **D5** — rich keyboard. Keep the modifiers test and unadvertise what cannot be honoured.

Do **not** cut FND-1/2, A1/A2, B1/B5, C3, D1/D2, E1/E3, or G1. They are the classes the field
sessions paid for.

---

## 10. Risks the team should track

| Risk | Signal | Response |
|---|---|---|
| `ToolCatalog`/`Host` becomes a merge bottleneck | Two tracks blocked on one file | One owner per sprint; schema patches reviewed by the other track |
| A slice is horizontal | Nothing demoable at review | Split by outcome, not layer; the demo is the test |
| Policy drift | A new tool bypasses the capability map | Full-catalogue `run` policy test; seam review |
| Fixture flakiness | A gate fails intermittently | Deterministic seed; exclude rather than weaken |
| Release blocked on notarization | J1 has no owner/credentials | Start the certificate in Sprint 0, not Sprint 6 |
| Field notes outrun the plan | A new note repeats a class | Add it to §11 of the plan, not a one-off patch |

---

## 11. Open questions for the team

1. Is four engineers the real shape, or three plus a shared release owner?
2. Is the two-week sprint cadence right, or should the first two sprints be one three-week
   "foundations" sprint?
3. Who owns the fixture site — Track 3 or a shared QA rotation?
4. Does the repo owner have the Developer ID/notary profile available in Sprint 0? J1 is the only
   external blocker.
5. Should slices be published as GitHub issues now, or kept in this note until the team agrees the
   granularity?
