# Reconciliation ledger — parent-owned

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Historical interaction-wave reconciliation. The canonical plan owns current status and scheduling; re-audit unmet criteria against existing code before dispatch.

Inputs: `.plan/design-1-surface.md`, `.plan/design-2-review.md`, `.plan/design-3-guards.md`,
`INTERACTION-SURFACE-PLAN.md`, and the Stage-3 critic findings. This file resolves every conflict
before the final report is written. It is not the deliverable.

## Resolutions

### R1 — Transport is fallback-first (overrides design-1 §D)
v1 does **not** use `sampling/createMessage`. The person-turn contract is tool-based and works with
any MCP client over stdio or HTTP:
- `notifications/crab/person_turn` — best-effort nudge (stdio: write `clientChannel`; HTTP: SSE).
- `get_person_turns` — the agent pulls pending turns (question + context + anchor).
- `answer_turn` — the agent posts the answer.
Sampling is a later accelerator when the client declares it. This removes `MCPOutgoingRequests` and
id-only answer routing from v1, and removes the "agent can't receive turns" disabled state. An agent
that never polls simply never answers; the panel shows "waiting for agent".

### R2 — One conversation panel (D15)
A thin, person-opened `ConversationPanel` (overlay) owns `PersonTurnModel`: composer, context chip,
the session's turns, answers, and the waiting state. It is the home of person→agent. It is **not**
the review inbox.

### R3 — One attention owner + notification (D16)
The always-on indicator is the **status-bar count dot** (design-2/3), not the session-bar dot. The
session bar is person-opened (design-3 W34). A macOS notification mirrors the same coalesced count:
title = app name, body = "N item(s) ready for review" (count only), no page text, no title, no URL;
rate-limited; permission requested on the first ready item. Clicking may activate the app but must
not raise/select a window or change context. If `UNUserNotificationCenter` does not deliver in the
ad-hoc dev build, ship in-app only and record it.

### R4 — Storage is `Workspace.workItems`, v4→v5 (overrides design-3's risk row)
Delete design-3's "separate store" row. `WorkItem` persists **no `EngineProfileID`** (C1): ids are
re-minted every launch (`BrowserController.swift:2330–2369`). Store `authorSessionID` for
attribution; `list_work` scopes by the live grant profile at call time. If per-profile work is ever
needed, add a stable durable profile key and extend `alignProfiles`.
Backout is honest: a v4 build refuses a v5 file by design; rollback means exporting/removing
`workItems` or restoring a backup, not silently downgrading.

### R5 — Provenance naming + ordering
One name: **`agentAuthored`** (design-1/2). Add **`personAuthorizedPixels`**. `ToolResult.provenance`
becomes `Set<ToolProvenance>` with `provenanceWorst` as the lossy wire string; `returnsPageContent`
becomes `returnsProvenance` with a derived Bool. **Provenance rows land before any work-tool row**,
because `agentAuthored` must exist for `list_work`/`submit_work` to compile.

### R6 — One inbox
Delete design-1's `Review (n)` disclosure and `isInboxPresented`. `WorkInboxView` +
`cmd.reviewAgentWork` (design-2) owns review. The conversation panel is separate (R2).

### R7 — Blocking ask survives a person-opened bar
`ask_user`/`request_permission` raise the content-free dot (and may raise the notification) instead
of auto-showing the bar. `ask_user` keeps its deadline and returns `.cancelled`/`.expired` if the
person never opens. D12 is unchanged.

### R8 — Agent→person page presentation (fills the "show you things" gap)
v1 ships a **person-summoned** "Show on page" action: the agent attaches a `highlight` artifact
(element handle/region); the inbox offers "Show on page"; only on the person's click does the app
draw an app-side overlay (the `AgentCursorState` pattern), and it clears on navigation or the
person's next interaction. This is pull-only and gives the agent→person direction a page-level
primitive without a pixel path.

### R9 — Cross-profile egress is consented, not just audited
A turn that carries text from a non-agent profile shows a one-time consent chip in the panel
("sends page text from <profile> to the agent") before send, and is audited with `initiator: person`
and a context digest. v1 defaults to agent-profile tabs; cross-profile is explicit per turn. This
closes the "agent induces it via `ask_user`" hole as far as v1 can.

### R10 — KR3/A6 honesty
Restate KR3: the gate catches new **direct** calls to the five verbs; the `ViewSignature` test
catches model-level context changes; focus/key-raise is covered by the structural offscreen-host
test plus manual A6. Mark A6 manual + structural, not lexical-gate.

### R11 — Audit is one row, with a context digest
One `AuditEntry.initiator/source` row. `person_turn` is a consumer, depends on both transports, and
records a **digest of the context**, not just the tab id, so A9's "audited with digests" is true.

### R12 — Cut capture-digest work (D14)
Cut design-3 W46 (capture digest): region capture is deferred, so it has no producer. Keep
`personAuthorizedPixels` as an inert enum case and say so.

### R13 — Acceptance gaps
Add rows/criteria for: A3 (region absent), A8-notification variant, A10 no-session model test,
A1 anchored-answer rendering (with the "only if the pane and viewport are unchanged" rule), A9
context digest.

### R14 — Split mega-tasks
Split design-2 W26 into model / persistence / scoping. Split design-1 W17 (send + gate + timeout).
Make design-2 W35 a payload test, not a grep.

### R15 — Status-line content
The always-visible status line may carry only static, app-authored strings. Agent-adjacent text
there is unprompted; add it to the gate's content rule.

## Backlog renumbering

| Final prefix | Source | Range |
|---|---|---|
| `G` | design-3 guards | G1–G17 (W46 cut) |
| `S` | design-1 surface | S1–S21 (add panel + show-on-page; drop review UI) |
| `R` | design-2 review | R1–R24 (profile key fixed; add notification row) |

## Final wave order

0. **Foundation (no user-visible change):** G1–G4 (gate + self-test + verb freeze), G11–G13
   (provenance enums/descriptor/set), R1–R5 (work-item model + v4→v5), S1–S3 (turn types + seam).
1. **Invariant gate:** G1–G4 (already in 0; Wave 1 is the gate alone if Foundation is split).
2. **Nothing moves:** G5–G10 (bar, sidebar, cursor, omnibox, reclaim, ViewSignature).
3. **Trust vocabulary:** G14–G17 (audit initiator, claim labels, docs).
4. **Person→agent:** S4–S21 (element-at-point, context menu, pull/answer tools, panel, selection ask,
   show-on-page, no-session states, egress consent).
5. **Background review:** R6–R24 (lifecycle, tools, inbox, attention + notification, tests).

Wave 0's gate (G1–G4) must merge before any surface row (D6).
