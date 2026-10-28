# Design 2 — Background work, durable artifacts, review lifecycle, attention

## Verdicts

1. **D4 home: (b) a top-level `Workspace.workItems` collection beside `archive`.** Reject (a) and (c) below.
2. **D8: one persisted `WorkItemState` on the item, one pure transition function, two actor classes.** The agent owns `drafted/running/ready-for-review`; the person owns the three verdicts; `done` is reachable from a verdict by either side.
3. **D12: `AgentWorkNotice` is a content-free value with no continuation.** The durable queue is `workspace.workItems`, not `AgentActivityModel.pendingRequests`.
4. **D13: `list_work` is the contract; the HTTP event is optional.** A stdio client receives no pushes at all.
5. **D2: the alert renders in the status bar as a passive count only.** The session-bar dot is not reused.
6. **Inbox: a `DownloadsView`-shaped overlay opened by command/menu, never by the alert.**

---

## 1. Durable artifact home (D4)

**Rejected (a), a new `SidebarItemContent` case.** `SidebarItemContent` is a pane-backed taxonomy: every product constructor makes `.tab` (`Workspace.swift:127,254`), `openTab` creates item *and* pane together (`Workspace.swift:117-132`), and the kind drives `fallbackTitle` and the URL accessors (`SidebarItem.swift:33-50,157-162`). Adding a case is a compile error at each switch site by design (`SidebarItem.swift:20-26`), which is right for tabs and wrong for work. Worse, the item would have to live in a space tier; the agent may write only its own space (D5), so the item is either invisible in the agent's space or an agent write into the person's space. Both fail the product.

**Rejected (c), a separate store.** It is workable — `HistoryStore` and `DownloadStore` are the pattern (`History.swift:51-80`; `Downloads.swift:136-170`) — but it creates a second durable root holding `SidebarItemID` references that live in the first. Two atomic saves cannot keep them consistent, and this repo deletes a second path rather than adding one (`WorkspaceStore.swift:284-285`). It also needs new wiring in `main.swift:99-105` and a new save call beside `persist()` (`BrowserController.swift:1925-1934`).

**Chosen (b).** `archive` is the precedent: a cross-space collection of things that outlive a live browser (`Workspace.swift:4-17,24-33`). Work is cross-space by nature. The existing hand-written decoder already tolerates additive fields (`Workspace.swift:263-276`), `save` is atomic (`WorkspaceStore.swift:90-105`), and `persist()` already writes after every workspace mutation (`BrowserController.swift:1925-1934`).

**Migration v4 → v5.** Set `WorkspaceSchema.current = 5` (`WorkspaceStore.swift:44`), add `case 4: return try WorkspaceMigration.migrateV4(data: data)` to `load` (`WorkspaceStore.swift:70-88`), and make `migrateV4` decode through the current model as an identity, exactly as `migrateV3` does (`WorkspaceStore.swift:289-295`). Add `workItems = try container.decodeIfPresent([WorkItem].self, forKey: .workItems) ?? []` to `Workspace.init(from:)` (`Workspace.swift:271-276`). **Bump rather than rely on tolerance:** a v4 build decoding a v5 file would ignore `workItems` and write them away on the next save — the same silent loss that justified the v3→v4 bump for `share` (`WorkspaceStore.swift:37-43`). Agent output must not disappear without a refusal.

**Payloads.** Every item carries `id: WorkItemID` (`wi_` prefix, validated like other ids, `ToolCatalog.swift:559-575`), `profileID` (scoping precedent: `History.swift:12-19`), `sessionID`, `title` (agent-authored), `state`, `revision`, `verdictNote`, `createdAt`, `updatedAt`.

- **Revealed tab:** `itemID: SidebarItemID`, `spaceID: SpaceID?`. Stores no title or URL; the UI resolves them from the model by id, the addressing rule the session bar already follows (`AgentSessionBar.swift:88-89`). A vanished item renders as unavailable (`AgentSessionBar.swift:94`).
- **Text summary:** `text` bounded at 16 KiB, `isTruncated`.
- **Links:** `[WorkLink { url, label }]`, max 50. Both fields are the agent's claims.
- **Comparison:** `title`, `columns: [WorkColumn { heading, cells: [String] }]`, `references: [SidebarItemID]`, max 6 columns × 40 rows.

Artifacts use explicit `{kind, value}` Codable in a new `WorkItemCoding.swift`, not synthesis — the same reason the sidebar format is hand-written (`SidebarItemCoding.swift:22-53`). Every item is labelled **"Agent's work — not verified"** in the UI; the payloads carry no page-derived title or text except link labels the agent wrote (D9; `ToolCatalog.swift:7-10`).

## 2. Review lifecycle (D8)

State lives once, in `WorkItem.state` in the workspace. Transitions live in one pure function, `transition(to:by:note:)`, testable without a browser — the same move as `canClosePane` (`Workspace.swift:134-143`).

| Transition | Actor | Note |
|---|---|---|
| create → `drafted` | agent | `submit_work` |
| `drafted` → `running` | agent | work started |
| `running` → `ready-for-review` | agent | work finished |
| `ready-for-review` → `approved` \| `changes-requested` \| `discarded` | person | verdict, optional note |
| `changes-requested` → `running` | agent | one deliberate back-edge: a revision |
| `approved` \| `discarded` → `done` | person or agent | clears the inbox |
| `changes-requested` → `done` | agent | abandons the work |

Any other edge is a typed error, not a silent no-op. The person sees the state in the inbox; the agent sees it only through `list_work` (D13), never a push. `done` items are hidden by default and pruned beyond 200, oldest first, on transition — mirroring the bounded activity log (`AgentActivityModel.swift:47-53`).

## 3. Non-blocking review queue (D12)

Add beside `AgentRequest`/`AgentRequestReply` (`AgentActivity.swift:141-196`):

```swift
public struct AgentWorkNotice: Identifiable, Sendable, Equatable {
    public let id: WorkItemID       // the work item, not a request
    public let sessionID: String
    public let state: WorkItemState
    public let at: Date
}
```

Add `func agentWorkDidChange(_ notice: AgentWorkNotice)` to the reporting seam with a default no-op, following `AgentActivityReporting`'s optional-method pattern (`AgentActivity.swift:209-239`). The durable queue is `workspace.workItems`; the notice is transient and never authoritative.

**Why it must not reuse `AgentRequest`:** `agentRequests` parks a `CheckedContinuation` (`AgentActivityModel.swift:105-110,39-45`) and the tool call blocks on the main actor until a person answers (`AgentSurfaceHost.swift:1520-1524`). A review has no waiting tool call. Parking one would hold a connection for hours, make the agent wait on a human — defeating supervised autonomy — and lose the verdict when the session is reaped at 3600 s (`AgentToken.swift:91`). `AgentRequestReply` also has no approve-with-note or discard semantics and is not persisted (`AgentActivity.swift:186-196`). Reusing it turns a background deliverable into a modal question.

## 4. How the agent learns the verdict (D13)

Two tools:

- **`list_work`** — args `work_id?`, `state?`, `limit?` (1–50, default 20). Returns newest-first items scoped to `grant.profileID`; `provenance: .agentAuthored`; `returnsPageContent: false` (D9 replaces that Bool with a class).
- **`submit_work`** — args `work_id?`, `state` (`drafted|running|ready-for-review` only), `kind`, `title`, `artifact` (a JSON **string**, because the transport reduces every argument to a scalar, `ToolCatalog.swift:790-797`; same shape as `ask_user.options`, `:522-530`).

Capabilities (`PolicyEngine.swift:249-309`): `list_work` → `.readSidebar`; `submit_work` → `.askUser`. The precedent is `report_activity`, which already puts agent-authored text in front of the person under `ask:user` without blocking (`PolicyEngine.swift:300-308`). A read-only grant must not be able to write. `verbsNeedingConfirmation` is unchanged (`PolicyEngine.swift:139`); the coverage test fails until both rows are mapped (`PolicyEngine.swift:196-199`). Responses use the standard envelope (`ToolCatalog.swift:23-40`). The agent polls after `ready-for-review`; an HTTP `notifications/crab/work_ready` event may accelerate, but stdio receives no pushes (`AgentEventBroadcast.swift:11-14,57-62`; Appendix A).

## 5. Attention signal (D2)

Five constraints, exactly:

1. **Outside the page.** Status bar only (`BrowserRootView.swift:754-845`); never a pane overlay (contrast the cursor ring, `BrowserRootView.swift:522-533`).
2. **Non-interactive.** A 7 pt dot plus count, `.allowsHitTesting(false)` — the same rule as the cursor ring (`BrowserRootView.swift:750`). No Button, no tap target.
3. **Content-free.** Count of ready items only. No title, summary, or tool name: titles are attacker-authored (`ToolCatalog.swift:7-10`) and summaries are agent claims; either would launder page text into apparent fact.
4. **Person-dismissable.** Opening the inbox acknowledges the current high-water count; a menu/palette command "Dismiss Agent Alert" acknowledges without opening. Clicking the dot is not a dismissal path.
5. **Rate-limited.** Notices coalesce into a 10 s window; at most one visual change per window; the count is a high-water mark, not a live ticker; no sound, dock badge, animation, or window activation.

The session-bar dot is **not** reused (`AgentSessionBar.swift:73-79`): it already means "a call is in flight", and a second meaning makes both unreadable. When a session is connected the bar may carry an ordinary "Review (3)" button — chrome, not the alert — following its Activity disclosure (`AgentSessionBar.swift:146-163`).

## 6. Inbox UI

A `WorkInboxView` overlay following `DownloadsView` exactly: centred panel, `.regularMaterial`, 12 pt corners, Escape closes (`BrowserRootView.swift:76-83,115-125`; `DownloadsView.swift:13-54`). Add `isWorkInboxPresented`, a `dismissTopmostOverlay` branch (`BrowserController.swift:2070-2085`), and a `cmd.reviewAgentWork` command (`CommandCatalog.swift:780-790` pattern; `BrowserController.swift:1119-1124`).

Per state:

- **drafted:** "Draft", muted; Discard only.
- **running:** last observed tool from the activity model (`AgentActivityModel.swift:151-153`); Discard.
- **ready-for-review:** artifact + Approve / Request changes (note field) / Discard.
- **approved:** "Approved"; Done.
- **changes-requested:** the person's note; "Waiting for the agent"; Discard.
- **discarded:** "Discarded"; Clear.
- **done:** hidden unless "Show completed".

Rendering: revealed tab → "Show tab" (person click; reuse the reveal path, `AgentSessionBar.swift:388-402`; disabled if the item is gone); summary → bounded scroll; links → URL as text plus Open (person click); comparison → grid. Every row carries the "Agent's work — not verified" chip. Nothing opens automatically; only the person opens the inbox.

---

## Backlog

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|---|---|---|---|---|---|
| W20 | Define `WorkItem`, `WorkItemID`, `WorkItemState` in BaseKit | general | mid | — | Types compile, are `Sendable`/`Equatable`/`Codable`, and a unit test asserts the seven state raw values |
| W21 | Define the four artifact payload types (`RevealedTab`, `TextSummary`, `Links`, `Comparison`) | general | mid | W20 | Each type has a size bound and a unit test constructing it |
| W22 | Write explicit `{kind,value}` Codable for `WorkArtifact` | general | fast | W21 | Round-trip test passes for all four kinds; unknown kind throws |
| W23 | Add `Workspace.workItems` and the v4→v5 schema bump | general | large | W20 | v4 fixture loads with empty `workItems`; v5 save/load round-trips; a v5 file on a v4 decoder is refused by the version probe |
| W24 | Implement `WorkItem.transition(to:by:note:)` | general | fast | W20 | Table test covers every allowed edge and rejects every disallowed edge with a typed error |
| W25 | Add `AgentWorkNotice` and `agentWorkDidChange` to the reporting seam | general | fast | W20 | Default no-op keeps existing conformers compiling; a test asserts the notice carries no title or prompt |
| W26 | Implement the work seam in `BrowserController`/`AgentWorkModel` | general | large | W23, W24, W25 | Create and transition mutate `workspace.workItems`, scope by profile, and call `persist()` |
| W27 | Reconcile `running` items at launch | general | mid | W26 | A persisted `running` item loads as `drafted` with a `stalledAt` timestamp and a test proves it |
| W28 | Prune terminal `done` items beyond 200 | general | fast | W26 | A test with 201 done items leaves the newest 200 and keeps non-done items |
| W29 | Add `list_work` descriptor and argument validation | general | mid | W20 | `tools/list` shows it; bad `work_id` prefix, `state`, and out-of-range `limit` each return a typed error |
| W30 | Add `submit_work` descriptor and artifact-JSON validation | general | mid | W21, W22 | A malformed artifact string and a verdict state are refused; a valid draft is accepted |
| W31 | Map both work tools in `PolicyEngine.toolCapabilities` | general | mid | W29, W30 | Coverage test passes; `submit_work` denies under a read-only grant |
| W32 | Dispatch `list_work` in `AgentSurfaceHost` | general | mid | W26, W29 | A call returns the envelope, scoped to the session profile, with `provenance: agentAuthored` |
| W33 | Dispatch `submit_work` in `AgentSurfaceHost` | general | mid | W26, W30 | A call creates/updates a durable item without parking a continuation; the tool returns once persisted |
| W34 | Build the attention model (acknowledgement watermark + 10 s coalescing) | general | mid | W25 | A burst of five notices produces at most one visible change per window; a test asserts the watermark |
| W35 | Render the passive status-bar indicator | general | fast | W34 | It shows only a dot and count, has `allowsHitTesting(false)`, and a source test finds no `Button` or title parameter |
| W36 | Add the "Dismiss Agent Alert" command and acknowledgement | general | fast | W34 | The command clears the indicator without opening the inbox; opening the inbox also acknowledges |
| W37 | Build the `WorkInboxView` overlay shell | general | mid | W23, W26 | `cmd.reviewAgentWork` opens it, Escape closes it, empty and filtered states render |
| W38 | Render revealed-tab and text-summary artifacts in the inbox | general | mid | W37 | Show-tab is disabled for a vanished item; long summaries scroll within the panel |
| W39 | Render links and comparison artifacts in the inbox | general | mid | W37 | A link opens only on a person click; a comparison renders as a bounded grid |
| W40 | Wire approve / request-changes / discard / done controls | general | mid | W37, W24 | Each control performs the legal transition, persists it, and a disallowed control is absent for its state |
| W41 | Write the pull-contract test over stdio | general | mid | W32, W33 | A stdio client that never opens an event stream reads a verdict via `list_work` |
| W42 | Write the alert invariant test | general | fast | W35 | A test fails if the indicator gains a title, a summary, a Button, or a page overlay |
| W43 | Write the restart durability test | general | fast | W23, W26 | Create → save → reload preserves item, state, artifact, and verdict note |

---

## Contract sketch

```swift
public enum WorkItemState: String, Sendable, Codable, CaseIterable {
    case drafted
    case running
    case readyForReview = "ready-for-review"
    case approved
    case changesRequested = "changes-requested"
    case discarded
    case done
}

public struct WorkItemID: Hashable, Sendable, Codable {
    public let rawValue: String            // "wi_…"
}

public enum WorkActor: Sendable { case agent, person }

public struct WorkItem: Identifiable, Sendable, Equatable, Codable {
    public let id: WorkItemID
    public let profileID: EngineProfileID  // the agent profile; scopes list_work
    public let sessionID: String
    public var state: WorkItemState
    public var title: String               // agent-authored claim
    public var artifact: WorkArtifact
    public var revision: Int
    public var verdictNote: String?
    public var createdAt: Date
    public var updatedAt: Date
}

// Codable is supplied by the explicit {kind,value} extension in WorkItemCoding.swift.
public enum WorkArtifact: Sendable, Equatable {
    case revealedTab(RevealedTab)          // itemID, spaceID?
    case textSummary(TextSummary)          // text (<=16 KiB), isTruncated
    case links(Links)                      // [url, label] (<=50)
    case comparison(Comparison)            // title, columns, references
}

public func transition(
    to next: WorkItemState,
    by actor: WorkActor,
    note: String? = nil
) -> Result<WorkItem, WorkTransitionError>

// list_work wire result (ToolResult.data is a JSON string)
{
  "tool": "list_work",
  "provenance": "agentAuthored",
  "data": "{\"items\":[{\"work_id\":\"wi_a1\",\"state\":\"changes-requested\",\"kind\":\"textSummary\",\"title\":\"Pricing comparison\",\"revision\":2,\"updated_at\":\"2026-10-24T10:00:00Z\",\"verdict_note\":\"Use the annual figures.\"}],\"count\":1}",
  "note": null
}

// submit_work artifact argument (a scalar string holding JSON)
{"kind":"links","value":{"links":[{"url":"https://example.com","label":"Example"}]}}
```
