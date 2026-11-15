# Interaction Surface Plan

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](MASTER-PLAN.md) is the sole active execution plan. This is a behavioral specification with historical wave status. Reconcile unmet criteria against current cooperation, handoff, feedback and provenance code before dispatch. The original FINAL/go-ahead text and local wave queue below are historical; the latest user direction activates Rust/Rune/Harbour implementation now, with browser acceptance retained for cutover/release in the master plan.

> **Status: FINAL — synthesized by a coordinated agent pipeline.**
> Mission, decisions, backlog, scope, risks, rubric, and verification are complete. The document
> is a plan; execution begins only on an explicit go-ahead (§14).

This document takes CrabScape from "a browser an agent can drive" to "a shared interaction surface
a person and an agent use together": the person hands the agent page context, the agent works in the
background and returns results for review, and the agent can never take over the person's view. It
is produced by a pipeline of coordinated sub-agents (reconnaissance → design → adversarial review),
with the parent owning reconciliation and this document. Appendix C records what each team changed.

## Progress

**Product target update, 2026-11-11:** the user approved the [Harbour design target](.plan/harbour-design-target.md)
and [saved mockup](.plan/design/harbour/approved-dark.html). The new follow-on **Snip** capability uses a
crab claw to capture a region, review it and attach it for explicit Send. D14 below records the original
v1 deferral, not a rejection of this selected goal. HAR-3–HAR-5 now track the work; the basic-browser
validation gate still comes first. The mockup does not establish native capture or image-turn delivery.

| Wave | Rows | State | Evidence |
|------|------|-------|----------|
| 0 — The gate | G1–G4 | **DONE** | `./scripts/check.sh` → ALL GATES PASSED; the self-test refuses three planted violations; `AgentVerbSurfaceTests` 3/3 |
| 1 — Nothing moves | G5–G10, G16 | **in progress** — G5–G9 done | G5: the bar is person-opened, the status-bar dot is content-free, `AgentActivityTests` 16/16. G6: the AGENT group is person-opened, the header is a count, `AgentSidebarSectionTests` 5/5. G7: the ring is confined to the active agent space and clears on person interaction; the sidebar mark persists; `AgentCursorAndActionTests` 10/10. G8: one omnibox write path refuses agent origin and a dirty field; `OmniboxSyncTests` 9/9. G9: attribution is agent-space-only and reclaim skips the on-screen pane; `AgentReclaimTests` 6/6. `./scripts/check.sh` ALL GATES PASSED (1013) |
| 2 — Trust vocabulary | G11–G15, G17 | pending | — |
| 3 — Foundation | R1–R4, S1–S8 | pending | — |
| 4 — Person→agent | S9–S17, S19–S21 | pending | — |
| 5 — Background review | R5–R25, S18 | pending | — |

Execution notes. G1's scan scope was revised from a person allow-list to **agent-reachable regions**
(the drafted allow-list false-positived on legitimate person helpers such as `newSpace`,
`cycleSpace`, and `activatePane`). G4 lives in `AgentSurfaceTests` rather than `FeaturesTests`
because it also asserts the catalogue-to-verb mapping, which needs `AgentSurface`.

Concurrent work. The working tree also contains an unrelated terminal-panel feature
(`TerminalKit`, `TerminalDock`, `cmd.toggleTerminal`) authored outside this plan. It was not
modified by any row here; the full gate happens to include its tests.

---

## 1. Mission

**Intent.** Ship a bidirectional interaction surface in which a person can hand page context to a
connected agent and the agent can return work for review, without the agent ever taking over the
person's view.

**Why.** Today the product is a competent but undifferentiated "browser an agent can drive."
Headless harnesses (Playwright MCP, browser-use, Chrome DevTools MCP) already do that, cross-platform.
The one asset they cannot have is a live, logged-in, human-curated session. This plan turns that
asset into the product: a supervised-autonomy console where background work is proposed, reviewed,
and accepted in the context where it happened.

---

## 2. Key results

| ID | Key result | Measure |
|----|------------|---------|
| KR1 | A person can hand context to an agent from the page | A selection and an element each start a person-initiated turn that reaches any connected MCP client and returns an answer shown in the conversation panel |
| KR2 | The agent can work in the background and request review | A work item reaches `ready-for-review` while the agent continues; the person opens, approves, requests changes, or discards it; the agent learns the verdict by pulling |
| KR3 | The no-ambush invariant is enforced, honestly | The gate blocks any **new direct call** to the five focus/context verbs; the `ViewSignature` test proves agent verbs do not change the person's model-visible view; focus/key-raise is covered structurally and manually. KR3 does **not** claim the lexical gate catches indirect effects |
| KR4 | Trust is preserved as the surface widens | New modalities carry explicit provenance classes; person turns and captures are audited with an initiator and a digest, not raw content |
| KR5 | The surface is honest when it cannot act | With no connected session, person-side affordances are disabled and say why |

---

## 3. Assumptions (stated)

- **The agent is external.** No model ships in the browser (D10). The browser never becomes an
  inference router and never learns model names or context windows.
- **macOS-only, single-user, local.** As today. Multi-user and cross-platform are out of scope.
- **One primary agent session** is the common case. Multi-session routing is designed for but not the
  v1 target.
- **The engine stays swappable and the agent surface stays removable.** New wiring goes through
  `BaseKit` protocols; `AgentSurface` remains a leaf.
- **No-ambush is a hard constraint.** Where a feature and the invariant conflict, the invariant wins.
- **The transport is fallback-first.** v1 must work with any MCP client over stdio or HTTP (D3).
  Sampling is a later upgrade.
- **Notifications are best-effort under D17.** The product intent is in-app plus a macOS
  notification (D16), but delivery depends on bundle identity and permission. A spike decides
  whether v1 ships it; if it cannot be delivered safely in the ad-hoc dev build, v1 ships in-app
  only and records the deviation. The first prompt must never be triggered by an agent.
- **Non-goals.** A full chat client or durable transcript store (a thin person-opened panel is in
  scope, D15); hosted inference; mobile/web clients; billing, licensing, and distribution (D17).

---

## 4. Locked design decisions

| ID | Decision | Choice | Rationale (from code) |
|----|----------|--------|-----------------------|
| D1 | Direction of agent→person presentation | **Pull only.** The agent populates an inbox; the person opens it | The person's view is sovereign; auto-opening reproduces the intrusion `AGENT-SURFACE.md` §8 already guards against for focus |
| D2 | What "small alert" means | Outside the page; non-interactive; **content-free** (count/dot, no title/summary); person-dismissable; rate-limited | Titles are attacker-authored (`ToolCatalog.swift:7`); an alert must not launder page text into apparent fact |
| D3 | Person→agent transport | **Fallback-first, tool-based.** `get_person_turns` + `answer_person_turn` work over stdio and HTTP with any client. A `notifications/crab/person_turn` nudge is best-effort. Sampling is a later accelerator | **User-locked.** Sampling support is uneven; betting v1 on it would exclude the common client |
| D4 | Where artifacts/review items live | **Durable `Workspace.workItems`**, schema v4→v5. Private-profile turns are not persisted | Sessions expire (`AgentToken.swift:91`); a review may sit overnight. Incognito must stay incognito |
| D5 | Who may write where | The agent writes only in its own space/profile; a handoff into the person's workspace is a **proposal the person accepts** | `agentOpenTab` already refuses any space but the agent's (`BrowserController.swift:2390`); the profile boundary is defended by `PolicyEngine` rule 3 |
| D6 | Enforcement of no-ambush | A **checked gate** for new direct calls (`scripts/check-no-ambush.sh` + `check.sh` step + self-test), plus a `ViewSignature` test for model-level context changes | A lexical gate cannot see indirect effects; the two nets are complementary, and the limits are stated (R10) |
| D7 | The agent cursor ring | **Confined** to the active agent space; clears on leaving it and on person interaction; never drawn on a page the person did not summon | It currently draws on the live page and persists (`BrowserRootView.swift:522–533`) |
| D8 | Review lifecycle | `drafted → running → ready-for-review → approved \| changes-requested \| discarded → done` | "Ready for review" is meaningless without states; the agent must wait without blocking |
| D9 | Provenance | Add **`agentAuthored`** (claims) and **`personAuthorizedPixels`** (captures). The normative value is a **set**; the wire keeps the scalar `provenance` plus a `provenanceClasses` array | The envelope has only `appState`/`pageContent` (`ToolCatalog.swift:11`); a scalar cannot express incomparable classes |
| D10 | Model | None bundled; the browser is never an inference router | `SelectionAction.swift:7` and the CLI both state that no model ships |
| D11 | Module boundary | Keep `AgentSurface` a removable leaf; new seams declared in `BaseKit` | `Package.swift:43–45`, `AgentActivity.swift:8` |
| D12 | Blocking vs non-blocking | Review rides a **new non-blocking** channel; `AgentRequest` stays the only blocking ask | Blocking a background agent on a review defeats supervised autonomy (`AgentActivity.swift:151`) |
| D13 | How "ready for review" reaches the agent | **Pullable by tool** (`list_work` / `submit_work`) as the contract; HTTP events are an accelerator | stdio clients receive no pushes (`AgentSurfaceHost.swift:152,1736`) |
| D14 | Region capture | **Deferred in original v1; approved follow-on Snip goal, 2026-11-11.** Selection + element remain the existing baseline; implement HAR-3–HAR-5 after the basic-browser gate | The original capture-seam blocker was recorded against the earlier engine. `EngineTab.capturePNG` now supplies a pixel-capture seam; region geometry, person-turn image attachments and the claw capture/review UI still need implementation and verification. See the [approved target](.plan/harbour-design-target.md). |
| D15 | Conversation surface | A **thin, person-opened in-app panel** hosting the turn and answer; session-scoped, no durable transcript | **User-locked.** Pull-only is preserved; it is not a chat client |
| D16 | Attention channel | In-app status-bar count **plus an optional content-free macOS notification**; permission asked only from a person action; never agent-triggered | **User-locked.** Reaches an unfocused person without carrying page text |
| D17 | Distribution | **Out of scope.** Personal/internal prototype: no notarization, signing identity, onboarding, billing, or download path | **User-locked.** Optimise for learning |
| D18 | Profile identity on durable items | **No persisted `EngineProfileID`.** Work items store `authorSessionID` for attribution; scoping uses the live grant profile at call time | Profile ids are re-minted every launch (`BrowserController.swift:2330–2369`); a persisted id orphans the item |
| D19 | Agent-adjacent chrome | The always-visible status line carries only static, app-authored strings | Agent text there is unprompted and unlabelled |
| D20 | Gate bypass | Agent extensions must not call `perform(CommandID)`; the gate covers it | `perform` is allow-listed as a person path, which would otherwise be an unaudited bypass |

---

## 5. Orchestration pattern

**Pattern:** pipeline with a fan-out reconnaissance stage, a parallel design stage, and an
adversarial verification stage. The parent owns integration and this document; no sub-agent talks to
the user.

```mermaid
flowchart TD
  P[Parent / Orchestrator] --> R{Stage 1 · Recon · fan-out}
  R --> R1[Explorer · agent surface & protocol]
  R --> R2[Explorer · UI & interaction surfaces]
  R --> R3[Explorer · domain model & persistence]
  R --> R4[Explorer · engine seam & page modalities]
  R --> R5[Explorer · security, policy, tests, gates]
  R1 & R2 & R3 & R4 & R5 --> D{Stage 2 · Design}
  D --> D1[Drafter · interaction surface & protocol]
  D --> D2[Drafter · review lifecycle, artifacts, attention]
  D --> D3[Drafter · invariant, trust, testing, sequencing]
  D1 & D2 & D3 --> V{Stage 3 · Verify}
  V --> V1[Critic · adversarial vs code]
  V --> V2[Critic · spec & executability]
  V1 & V2 --> P2[Parent · reconcile & write report]
```

**Why this shape.** Five largely independent subsystems (variety) justify a recon fan-out; the
design work is coupled and needs the recon, so it fans out only after; the output sets a security
invariant, so it gets adversarial review before the parent delivers.

---

## 6. Team and subtasks

| Team | Role | Model tier | Goal | Success criterion |
|------|------|-----------|------|-------------------|
| Recon | Explorer (`explore`) ×5 | fast/mid | Map protocol, UI, domain, engine, security | Cited facts; no design proposals |
| Design | Drafter (`general`) ×3 | large | Three workstream designs | Decisions + dispatch-ready backlog |
| Verify | Critic (`general`) ×2 | large | Adversarial vs code; spec/executability | Blockers found before delivery |
| Synthesis | Parent | large | Reconcile, renumber, write the report | One coherent plan |

Execution roles for §8: **Implementer** (`general`), **Verifier** (`shell`/`general`), **Docs**
(`general`). Escalation: a `fast` or `mid` row that fails twice is retried one tier up.

---

## 7. Subtask briefs

**Wave 0 — the gate.** Goal: make a new direct focus/context call fail the build. Files:
`scripts/check-no-ambush.sh`, `scripts/check.sh`, `scripts/no-ambush-selftest.sh`,
`Tests/FeaturesTests/AgentVerbSurfaceTests.swift`. Constraint: the gate is lexical and region-scoped;
its header must state what it cannot see. Done when a planted `focusAddressBar()` in an agent
extension block fails and the clean tree passes.

**Wave 1 — nothing moves.** Goal: fix the five current violations. Files:
`BrowserController.swift`, `BrowserRootView.swift`, `SidebarView.swift`, `AgentSessionBar.swift`,
`AgentActivityModel.swift`, `AgentReclaimTests.swift`. Constraint: no surface feature lands here.
Done when the `ViewSignature` test passes for every agent verb and a person command still moves it.

**Wave 2 — trust vocabulary.** Goal: provenance classes, the wire set, audit initiator, claim
labels. Files: `ToolCatalog.swift`, `AgentEvents.swift`, `BrowserSnapshot.swift`,
`AgentSurfaceHost.swift`, `AuditLog.swift`. Constraint: `agentAuthored` must exist before any
work-tool row compiles. Done when the two enums are `CaseIterable`, equal, and the wire is
backward-compatible.

**Wave 3 — foundation.** Goal: work-item model, schema v4→v5, element-at-point types, person-turn
types, pending-turn store, stdio push. Files: `BaseKit/WorkItem*.swift`, `Workspace.swift`,
`WorkspaceStore.swift`, `EngineBridge/EngineElementAtPoint.swift`, `AgentSurface/*`. Constraint:
private-profile turns are not persisted. Done when types compile and migrations round-trip.

**Wave 4 — person→agent.** Goal: selection ask, element ask, the panel, the two turn tools, egress
consent, caps. Files: `BrowserRootView.swift`, `BrowserController.swift`, `CefEngineTab.swift`,
`AgentSurfaceHost.swift`, `ToolCatalog.swift`, `PolicyEngine.swift`. Done when a person can ask from
a selection and an element and see the answer in the panel.

**Wave 5 — background review.** Goal: lifecycle, inbox, attention, notification, show-on-page.
Files: `Features/WorkInboxView.swift`, `AgentActivityModel.swift`, `AgentSessionBar.swift`,
`BrowserRootView.swift`. Done when the agent can submit work and the person can review it, and the
agent can pull the verdict.

---

## 8. Individually enumerated backlog

Model tier: `fast` = mechanical, `mid` = local reasoning, `large` = contract/security/durability.
Parallel-safe rows are marked `‖` in the Work cell.

### Wave 0 — The gate (nothing user-visible)

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| G1 | Write `scripts/check-no-ambush.sh`: scan the **agent-reachable regions** (`AgentSurface`, the five BaseKit protocol files, every `extension BrowserController: Agent…` block) for the five focus/context verbs and `perform(CommandID)`; empty baseline; stale-entry failure; header states the lexical limit. The drafted person allow-list was dropped: legitimate person helpers call the same verbs and false-positive | general | large | — | Exits 0 on the current tree (27 files, 5 blocks); exits 1 on a planted focus/context call in an agent-reachable region; the self-test proves both |
| G2 | Wire the gate into `scripts/check.sh` after engine-seam, before build | general | fast | G1 | A deliberate violation fails before `swift build` starts |
| G3 | `scripts/no-ambush-selftest.sh` with a failing fixture and a clean-tree assertion | general | mid | G1, G2 | Fails if either assertion inverts |
| G4 | `AgentVerbSurfaceTests`: freeze `AgentActionPerforming` and `AgentPageActing` verb sets; map every `ToolCatalog.acting` tool to a verb | general | mid | — | Adding/renaming/removing a verb fails; an unmapped acting tool fails |

### Wave 1 — Nothing moves

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| G5 | Replace the auto-shown session bar with a status-bar count dot; the bar becomes person-opened. Blocking asks raise the dot (and may raise a notification) | general | mid | G2 | Connecting a session leaves the bar closed; the always-on indicator carries no activity string |
| G6 | Collapse the AGENT sidebar group behind a person-opened disclosure showing a count only | general | mid | G2 | With agent tabs open and no person action, no agent row or title is visible |
| G7 | Confine the cursor ring to the active agent space; clear on leaving and on person interaction | general | mid | G2 | Ring absent after leaving the agent space or clicking in the pane; cursor tests updated |
| G8 | Route every omnibox write through `syncOmnibox(itemID:origin:)`, refusing agent origin and a dirty field | general | mid | G2 | Agent navigation on the visible agent tab leaves `omniboxText` unchanged; person navigation still updates |
| G9 | Make `agentReclaimTabs` honour the on-screen last-pane rule; add `requireAgentItem` to `agentAttributeTab` | general | mid | G2 | Reclaim while viewing the agent space leaves the shown pane intact; `AgentReclaimTests` rewritten; a user-space item cannot be attributed |
| G10 | `ViewSignature` test suite: every agent verb leaves `(active space/pane/item, omnibox, focus request, reveal token, tier order, selection, pane ids)` equal; a person command changes it; name scroll as an uncovered residual | general | mid | G5–G9 | All agent verbs pass; `cmd.newTab` fails the equality control; the file names the residual |
| G16 | Close the `perform(CommandID)` bypass: agent extensions may not call it, and the gate checks it | general | mid | G1 | A planted `perform` call in an agent extension fails the gate |

### Wave 2 — Trust vocabulary

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| G11 | Add `agentAuthored` and `personAuthorizedPixels` to `ToolProvenance` and `AgentEventProvenance`; add `CaseIterable` to both; cross-enum equality test | general | mid | G4 | The two `CaseIterable` sets are equal; raw wire values asserted |
| G12 | Replace `ToolDescriptor.returnsPageContent: Bool` with `returnsProvenance: Set<ToolProvenance>`; keep a derived Bool | general | mid | G11 | Every descriptor states a non-empty set; `CapabilityPayload` still emits its key and agrees |
| G13 | Keep the scalar `ToolResult.provenance` for wire compatibility; add `provenanceClasses: [ToolProvenance]`; hand-written Codable; thread through `BrowserSnapshot`, `AgentSurfaceHost`, events | general | large | G12 | Golden JSON has both keys; an old-shape client still parses the scalar; a mixed result reports every class |
| G14 | Add `initiator`/`source` to `AuditEntry`; make `transport` optional or add a `local` case; tolerant decode of old lines | general | mid | — | Round-trip passes; a pre-change line decodes as `.agent`; a person turn does not lie about transport |
| G15 | Label agent-authored text as a claim in the request card and activity line | general | mid | G11 | One `AgentClaim.label` renders both; its output is distinct from app-state styling |
| G17 | Update `AGENT-SURFACE.md` and both README test counts; document the gate's limits, provenance classes, and audit initiator | general | fast | G13, G14 | README names every gate; both counts match `test-count.sh`; the doc lists four classes |

### Wave 3 — Foundation

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| R1 | Define `WorkItem`, `WorkItemID`, `WorkItemState` in `BaseKit` | general | mid | — | `Sendable`/`Equatable`/`Codable`; seven raw values tested |
| R2 | Define the four artifact payloads (`revealedTab`, `textSummary`, `links`, `comparison`) | general | mid | R1 | Each has a size bound and a construction test |
| R3 | Explicit `{kind,value}` Codable for `WorkArtifact` | general | fast | R2 | Round-trip for all four; unknown kind throws |
| R4 | Add `Workspace.workItems` + v4→v5 migration; **no persisted `EngineProfileID`**; private-profile turns excluded from persistence | general | large | R1 | v4 fixture loads empty; v5 round-trips; a private-profile item is absent after save; a v4 build refuses a v5 file |
| S1 | `EngineElementAtPoint` + report + `__crab_element_at_point__` sentinel + parse | general | mid | — | Wrong sentinel returns nil; `element: nil` and element fixtures decode |
| S2 | `requestElementAtPoint(_:timeout:)` on `EngineTab` + `elementFromPoint` ancestor-walk script, correcting for page zoom/devicePixelRatio | general | mid | S1 | Default returns nil; at 150% zoom the handle resolves to the element under the point, not its neighbour |
| S3 | Wire the fifth read into `CefEngineTab` (relay, expect-before-inject, router sentinel) | general | mid | S1, S2 | Owner-tab mismatch drops; a late report after timeout drops |
| S4 | `EngineContextMenuRequest` + delegate methods with safe defaults | general | mid | — | Existing conformers compile unchanged |
| S5 | Implement `configureContextMenu` / `contextMenuCommand` at a reserved command id | general | mid | S4 | The item appears only when allowed; choosing it calls the delegate once; CEF items untouched |
| S6 | `PersonTurnRequest`/`Anchor`/`PersonTurnReply` + `AgentTurnAsking` seam in `BaseKit` | general | large | — | `Features` compiles without importing `AgentSurface`; seam test |
| S7 | Pending-turn store in the host: session-scoped, bounded, expiring | general | mid | S6 | A turn is readable once, expires, and never leaks across sessions |
| S8 | Host-owned stdio `send` + session-targeted `publish(_:to:)` for HTTP (identity-checked) | general | large | S7 | A stdio client receives a nudge; two HTTP sessions on one profile each receive only their own |

### Wave 4 — Person→agent

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| S9 | `get_person_turns` descriptor + validation + policy row (`ask:user`) | general | mid | S6, S7 | Bad args return typed errors; a read-only grant cannot call it |
| S10 | `answer_person_turn` descriptor + validation + policy row (`ask:user`) | general | mid | S6, S7 | A malformed answer is refused; a valid answer resolves the turn |
| S11 | Dispatch both turn tools in `AgentSurfaceHost` | general | mid | S9, S10 | A turn round-trips over stdio and HTTP; no continuation parks |
| S12 | `PersonTurnModel` + the thin `ConversationPanel` (D15), Escape wired through `isOverlayPresented` | general | large | S6, S11 | The panel opens only on a person action; Escape closes it; no turn changes the active space/pane/tab |
| S13 | Add the `Ask` action to `SelectionActionBar` + `askAboutSelection()` | general | fast | S12 | Enabled only with a session; one click dispatches one turn and clears the selection |
| S14 | Context-menu item + `askAboutElement(at:)` controller path | general | mid | S3, S5, S12 | Right-click adds one item; choosing it builds a turn with handle/role/text/box; a timeout yields a status message, not a guessed anchor |
| S15 | Cross-profile consent chip + audit for turns carrying non-agent-profile text | general | mid | S12, G14 | The chip names the profile; send is blocked until confirmed; the audit records `initiator: person` and a context digest |
| S16 | Cap turn context at 16 KiB in the engine/dispatch; test select-all on a large page | general | mid | S6 | A huge selection is truncated with `isTruncated`; the MCP line stays bounded |
| S17 | No-session and no-agent states with reasons in the label | general | fast | S12 | With no session, `Ask` is disabled and names the repair; a refusal after click reports it |
| S19 | Anchored-answer rule: render on the page only if the tab is still the visible pane and the viewport is unchanged; otherwise panel-only | general | mid | S12 | Scrolling or navigating before the answer arrives prevents an overlay |
| S20 | No-ambush regression test over every person-turn path | general | mid | S13, S14 | Fails if a turn path calls the five verbs or `perform` |
| S21 | Golden-JSON contract tests for the turn nudge and both tools (no sampling in v1) | general | mid | S11 | Fixtures assert provenance, caps, and that no `modelPreferences` is sent |

### Wave 5 — Background review

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| R5 | Implement `WorkItem.transition(to:by:note:)` | general | fast | R1 | Every allowed edge passes; every disallowed edge returns a typed error |
| R6 | `AgentWorkNotice` + `agentWorkDidChange` with a default no-op | general | fast | R1 | Existing conformers compile; the notice carries no title or prompt |
| R7 | Work model seam: create/transition/persist, scoped at call time | general | large | R4, R5, R6 | Mutations persist; a relaunch keeps state; no persisted profile id |
| R8 | Reconcile `running` items at launch | general | mid | R7 | A persisted `running` item loads as `drafted` with a `stalledAt` timestamp |
| R9 | Prune terminal `done` items beyond 200 | general | fast | R7 | 201 done items leave the newest 200 and keep non-done items |
| R10 | `list_work` descriptor + validation | general | mid | R1, G11 | `tools/list` shows it; bad id/state/limit return typed errors |
| R11 | `submit_work` descriptor + artifact-JSON validation | general | mid | R2, R3 | A malformed artifact and a verdict state are refused; a valid draft is accepted |
| R12 | Map both work tools in `PolicyEngine` | general | mid | R10, R11 | Coverage passes; `submit_work` denies under a read-only grant |
| R13 | Dispatch `list_work` | general | mid | R7, R10 | Returns the envelope, scoped to the live grant profile, `agentAuthored` |
| R14 | Dispatch `submit_work` | general | mid | R7, R11 | Creates/updates a durable item without parking a continuation |
| R15 | Attention model: acknowledgement watermark + 10 s coalescing | general | mid | R6 | Five notices produce at most one visible change per window |
| R16 | Status-bar count dot | general | fast | R15 | Dot + count only; `allowsHitTesting(false)`; no title/summary |
| R17 | "Dismiss Agent Alert" command | general | fast | R15 | Clears the indicator without opening the inbox; opening also acknowledges |
| R18 | macOS notification channel: content-free body, permission only from a person action, never agent-triggered, bundle-identity gated; include a spike | general | large | R15 | Spike records whether the ad-hoc build delivers; if not, in-app only and the deviation is documented; a notification never carries page text and never raises a window |
| R19 | `WorkInboxView` shell + `cmd.reviewAgentWork` + Escape | general | mid | R4, R7 | Opens on command, closes on Escape, empty/filtered states render |
| R20 | Render revealed-tab and text-summary artifacts | general | mid | R19 | Show-tab is disabled for a vanished item; long text scrolls |
| R21 | Render links and comparison artifacts | general | mid | R19 | A link opens only on a person click; a comparison renders as a bounded grid |
| R22 | Approve / request-changes / discard / done controls | general | mid | R19, R5 | Each performs the legal transition and persists; illegal controls are absent |
| S18 | "Show on page": person-summoned highlight overlay for a `highlight` artifact | general | mid | R19, S12 | The agent cannot draw; the person's click draws; it clears on navigation or interaction |
| R23 | Pull-contract test over stdio | general | mid | R13, R14 | A stdio client that never opens a stream reads a verdict via `list_work` |
| R24 | Alert invariant test (in-app and notification) | general | fast | R16, R18 | Fails if either carries a title, summary, Button, or page overlay |
| R25 | Restart durability test | general | fast | R4, R7 | Create → save → reload preserves item, state, artifact, verdict note; a private-profile item is gone |

---

## 9. Scope (hard)

**In:** KR1–KR5; the backlog in §8; the invariant gate; the durable work-item model; the thin
conversation panel; the review inbox; the content-free alert and best-effort notification; the
person-summoned show-on-page highlight.

**Out:** region/pixel capture (D14); MCP sampling (later accelerator); a full chat client or durable
transcript; hosted inference; cross-platform; multi-user; billing, licensing, notarization,
onboarding, and distribution (D17); capture-digest plumbing (no producer); per-profile work-item
scoping beyond the live grant.

**Minimal v1 surface:** a person can select text or right-click an element, ask a connected agent, and
see the answer in a panel; an agent can submit a work item, the person can review it in an inbox, and
the agent can pull the verdict. Nothing auto-opens; the only always-on signal is a count.

---

## 10. Risks and backout

| Risk | Why it bites | Mitigation | Backout |
|------|--------------|------------|---------|
| Gate gives false confidence | It is lexical; the five current violations are view-state/assignment/closePane, and `perform` was a bypass | `ViewSignature` (G10) is the second net; G16 closes `perform`; the script header states the limit | Add the site to the scan set and a signature assertion in the same change |
| stdio push safety | The host has never written to `clientChannel`; queue safety is unverified | The fallback is a **pull** tool; the nudge is best-effort, so a failed push degrades to polling | Drop the nudge; the tools still work |
| HTTP fan-out leak | `publish` broadcasts to all streams | `publish(_:to:)` with an identity check; a two-session test | Revert to pull-only |
| Notification not deliverable | Ad-hoc signing changes the cdhash each build; `UNUserNotificationCenter` needs a bundle proxy; the first prompt could be an ambush | R18 spike; gate on bundle identity; prompt only from a person action; in-app-only fallback | Ship in-app only; record the deviation |
| Profile-id orphaning | `EngineProfileID` is re-minted each launch | D18: no persisted id; scope at call time | None needed; the schema never stores one |
| Incognito leak | `persistableWorkspace` copies the document | Private-profile turns excluded from persistence (R4); test | Delete the item; the workspace is untouched |
| Pixel egress | A capture leaves the machine | D14 defers capture; `personAuthorizedPixels` is inert | No capture path ships |
| Provenance laundering | Agent text is trusted-as-agent but unverified | `agentAuthored` + claim labels (G15); the set is normative | Revert G15; the enum cases are additive |
| Cross-profile egress | A turn can carry Default-profile text to a denied agent | Per-turn consent chip (S15); default to agent-profile tabs; audit | Disable cross-profile turns |
| Schema rollback | v5 is refused by a v4 build by design | Document the refusal; export/remove `workItems` or restore a backup | Restore the v4 file; no silent downgrade |
| Invisible background work | Removing the auto bar makes activity easier to miss | Count dot + optional notification + inbox badge | Re-enable the bar behind a setting only if the dot proves insufficient |
| Element anchor at zoom | Menu coords are DIPs; DOM coords are CSS px | S2 divides by zoom/devicePixelRatio; a zoom fixture | Reject the turn rather than guess |

---

## 11. Rubric / acceptance

| # | Criterion | Evidence required | Gate |
|---|-----------|-------------------|------|
| A1 | Person→agent round trip | A selection and an element each start a turn, reach any connected client, and the answer appears in the panel | Integration test + manual |
| A2 | Element context | Right-click offers send; the payload carries handle, role, text, box | Unit test of the point read + manual |
| A3 | Region capture is absent, not broken | No "circle" affordance; D14's gate condition documented | Review |
| A4 | Background review | An item reaches `ready-for-review` while the agent continues; the person acts on it | Integration test |
| A5 | Agent learns the verdict | A stdio agent pulls the verdict after the person acts | Integration test |
| A6 | No focus theft | With another app frontmost, an agent acts; the person's window does not become key, raise, or take first responder | Structural offscreen-host test + manual (not the lexical gate) |
| A7 | No context change | Agent verbs leave the `ViewSignature` equal; a person command changes it | `ViewSignature` test |
| A8 | Alert is content-free | The in-app indicator and the notification carry a count only — no title, URL, or summary | Payload test + manual |
| A9 | Trust preserved | Every new modality carries a class; person turns and captures are audited with an initiator and a digest | Provenance tests + audit inspection |
| A10 | Honest when unconnected | With no session, affordances are disabled and name the reason | Model test + manual |

---

## 12. Verification

**Automated:**

```bash
./scripts/check.sh            # engine seam + no-ambush + build + tests + documented count
./scripts/no-ambush-selftest.sh
./scripts/test-count.sh       # update both README counts
```

**Manual (per wave, on a real build):**
1. Launch; connect an agent via `crab`/`crab-mcp`.
2. Put another app frontmost; trigger an agent action; confirm the person's window does not move,
   raise, or take focus.
3. Select a paragraph, ask, and confirm the answer appears in the panel and the page is unchanged.
4. Right-click an element, send, and confirm the turn carries the right element at 100% and 150% zoom.
5. Leave the agent working, switch away, and confirm the only change is a content-free count (and a
   content-free notification if the spike passed).
6. Open the inbox, approve one item and discard another, and confirm the agent receives both verdicts
   via `list_work`.
7. Quit and relaunch; confirm durable artifacts survive and private-profile turns do not.

---

## 13. Deliverable

A reviewable change set, or a short series of PR slices matching the wave order, that ships the
surface, the invariant gate, the durable review loop, the thin panel, and the content-free alert;
lands the gate before any surface row; adds the provenance classes and audit initiator; and updates
both README counts and `AGENT-SURFACE.md`.

"Done" means `./scripts/check.sh` passes on a clean checkout, the manual script passes, and A1–A10
are each evidenced.

---

## 14. Execution gate

This is a plan. Execution begins only on an explicit go-ahead. When it does, work proceeds in wave
order (0 → 5), respecting `Depends on`, with Wave 0's gate merged before any surface row.

---

## Appendix A — Reconnaissance facts (cited)

**Protocol.** No server→client request primitive exists (`MCPProtocol.swift:17–24`); `MCPServer`
silently drops id-only lines (`MCPServer.swift:114–117`). stdio clients receive no pushes
(`AgentSurfaceHost.swift:152,1736`); HTTP events are broadcast to all streams
(`AgentEventBroadcast.swift:14,57–62`). Grants: `acting` = `[readSidebar, readPage, actTabsOwn,
actPage, askUser]`, bound to the agent profile, fail-closed (`AgentSurfaceHost.swift:684–692`).

**Engine.** Reads invert direction: nonce, `expect` before inject, `await wait`, `nil` on timeout;
match requires nonce and owner tab (`ConsoleReportRelay.swift:71–134`). Selection is pushed with text
and box, uncapped, no nonce (`EngineSelection.swift:28–53`; script `CefEngineTab.swift:430–459`).
No capture API exists in CefKit; windowed tabs have no pixel access (`EngineApplication.swift:17`).
A page context menu **is** reachable: `CefBrowserDelegate` declares `configureContextMenu` and
`contextMenuCommand` (`CefKit/CefBrowserDelegate.swift:96,100`), with a mutable `CefMenuModel` and a
reserved command-id range (`CefContextMenu.swift:89–96`). Menu coordinates are DIPs
(`CefContextMenu.swift:25–28`); DOM coordinates are CSS px.

**Domain.** `easel`/`document`/`sharedObject` are modelled but never materialised
(`Workspace.swift:127,254`). Profile ids are re-minted every launch and re-aligned by name
(`BrowserController.swift:2330–2369`); `HistoryEntry.profileID` already carries the resulting latent
bug (`History.swift:19,156–162`). v3→v4 is the additive-bump precedent (`WorkspaceStore.swift:289–295`);
`save` is atomic (`:90–105`). `persistableWorkspace` copies the document minus private spaces
(`BrowserController.swift:1903–1922`).

**Security.** Policy is deny-by-default, rules in order (`PolicyEngine.swift:143–190`); the only L3
verbs are `navigateFile`/`executeScript`; `PolicyRequest` has nowhere to put page content, enforced
by reflection (`PolicyEngineTests.swift:566–577`). Audit stores argument digests and target ids,
never values (`AuditLog.swift:26–56`). Test inventory: 80 files, 303 `@Test` + 674 XCTest = 977;
README gates `:99` and `:69` is stale. Gate pattern: `check-engine-seam.sh:14–52`, `check.sh:26–34`.

---

## Appendix B — Reconciliation and critic findings

The pipeline produced 17 material corrections. The load-bearing ones:

1. **Transport inverted to fallback-first (D3).** The original design used sampling-first; the common
   stdio client cannot declare it, so the flagship gesture would be dead. The tool-based pull works
   everywhere.
2. **Two inboxes collapsed (R6).** Design-1's `Review (n)` and design-2's `WorkInboxView` would both
   have shipped. One owns review; the panel owns conversation.
3. **The conversation panel was missing (D15).** Added as its own model, view, and rows.
4. **Cross-profile egress is a grant bypass (R9).** A person turn can carry Default-profile text to a
   denied agent, and an agent can induce it. Per-turn consent added.
5. **No persisted profile id (D18).** Profile ids are re-minted; persisted work items would orphan.
6. **The gate cannot catch the five current violations (R10).** It catches new direct calls only; the
   `ViewSignature` test and explicit fix rows carry the rest. KR3 was restated.
7. **`perform` was an open bypass (D20).** Agent extensions may not call it; the gate checks.
8. **The wire would break (G13).** A `Set` stored property would encode as an array. The scalar stays;
   a `provenanceClasses` array is additive.
9. **Provenance precedence was incoherent.** The set is normative; the scalar projects the
   highest-egress class (`personAuthorizedPixels > pageContent > agentAuthored > appState`).
10. **No byte cap on turn context.** `EngineSelection.text` is uncapped; a select-all floods the
    console and the MCP line. Capped at 16 KiB in the engine.
11. **Durable work items defeat incognito.** `persistableWorkspace` copies the document; private
    turns are excluded.
12. **Notifications are not shippable as assumed (D16 caveat).** Ad-hoc signing changes the cdhash
    each build; `UNUserNotificationCenter` needs a bundle proxy; the first prompt could be an ambush.
    R18 spikes it, gates on bundle identity, and permits an in-app-only fallback.
13. **Element anchors at zoom.** Menu coords are DIPs, DOM coords are CSS px; the script must divide.
14. **`agentAttributeTab` lacks the space check.** The boundary fix belongs there, not only in reclaim.
15. **Escape was unwired.** The panel/inbox must be added to `isOverlayPresented`.
16. **Provenance enums are not `CaseIterable`.** The equality test needs the conformance.
17. **`AuditEntry.transport` is non-optional.** A person turn would have to lie; add a `local` case or
    make it optional.

---

## Appendix C — Pipeline log

- **Stage 1 (recon, 5 explorers):** protocol, UI, domain, engine, security. Produced the cited facts
  in Appendix A and changed two decisions before design (region capture deferred; review must be
  pullable by tool).
- **Stage 2 (design, 3 drafters):** surface/protocol, review/artifacts, guards/trust. Produced three
  designs and ~60 backlog rows.
- **Stage 3 (verify, 2 critics):** adversarial-vs-code and spec/executability. Found the transport
  gap, the missing panel, the duplicate inbox, the wire break, the notification infeasibility, and
  the gate's false-negative surface. All 17 corrections above are resolved in this document.
- **Parent synthesis:** reconciled conflicts, renumbered the backlog into G/S/R, restated KR3, and
  wrote this report. The draft files remain in `.plan/` for audit.
