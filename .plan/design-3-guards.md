# Design 3 — Invariant enforcement, provenance, audit, testing, rollout

Scope: D6 (checked gate), D7 (cursor ring), D9 (provenance), audit initiator, test strategy, wave
sequencing. No source file is modified by this document.

## Verdicts first

1. **Three of the five cited behaviours are true no-ambush violations**: the auto-appearing session
   bar, the omnibox rewrite while the person views the agent space, and `agentReclaimTabs` emptying
   the on-screen pane set. Two are conditional: the cursor ring is confined to the agent space but
   is unprompted and non-expiring; the agent's pin/move verbs cannot reorder the person's rows at all
   (`BrowserController.swift:2507-2510` gates them to the agent space), so the violation there is the
   always-visible AGENT group, not the reordering.
2. **The D6 gate cannot be a call-graph analysis in bash.** It is a lexical check over named
   agent-facing regions plus an allow-list of person-only entry points. It will stop a *new* direct
   call to the five methods; it will not stop an indirect effect like the omnibox rewrite. The
   view-signature test (W39) is the complementary enforcement, and both are required.
3. **`ToolProvenance` cannot absorb the two new classes as a single "worst" value.** `appState` /
   `pageContent` are on one axis; pixels and agent claims are on others. The truthful shape is a
   **set**, with the existing single value retained only as a lossy compatibility projection.
4. **Two Appendix A citations are stale**: `hasAgentSessionBarContent` is at
   `AgentActivityModel.swift:245-247`, not `BrowserController.swift:244-247` (that range is
   `AgentCursorState`); and the cursor clear is at `BrowserController.swift:1972-1974`, not
   `BrowserRootView.swift:1972-1974` (that file is 846 lines).

## Design

### 1. The gate (D6)

`scripts/check-no-ambush.sh` follows `check-engine-seam.sh:14-52`: `cd` to the repo root, count what
it checked, print each match to stderr, exit 1 on any violation. The forbidden pattern is

```
(activate\(pane:|select\(space:|select\(item:|focusAddressBar\(\)|revealActiveTab\(\))
```

Scanning *all* of `Sources/` would fail on the legitimate person paths, so the scan set is
region-scoped and explicit:

- every file under `Sources/AgentSurface/` (it cannot reach these methods today; the check keeps a
  future seam from handing them over);
- the five agent-facing protocol declarations in `Sources/BaseKit/` (`AgentActionPerforming.swift`,
  `AgentPageActing.swift`, `AgentPageReading.swift`, `AgentNavigationObserving.swift`,
  `AgentSurfaceControlling.swift`) — a new requirement named `agentActivatePane` must not appear;
- every `extension BrowserController: Agent…` block in `Sources/Features/BrowserController.swift`,
  extracted with `awk '/^extension BrowserController: Agent/{f=1} f{print} f&&/^}/{f=0}'`.

The remainder of `Sources/Features/` is scanned too, but a match is only a violation when the
enclosing `func` name is not in the allow-list of person-only entry points:
`BrowserController.swift:perform` (`:967-970`), `BrowserRootView.swift:paneContent` (`:557`),
`SidebarView.swift:agentRow` (`:254-258`), `AgentSessionBar.swift:revealAgentItem` (`:396-401`).
Enclosing-function extraction is `awk` over the file up to the match line; it is coarse, and the
script header should say so.

A baseline file `scripts/no-ambush-baseline.txt` holds `path:symbol` entries for a violation that
cannot be fixed in the same session. It is **empty at landing**, and the gate fails if an entry
matches nothing — the ratchet only turns down. Wiring is a new `step "no ambush"` in
`scripts/check.sh` after the engine-seam step (`:26-29`) and **before** `swift build` (`:31-34`),
so the gate is the cheapest thing that can fail.

The verb-set test lives at `Tests/FeaturesTests/AgentVerbSurfaceTests.swift`. Swift has no runtime
reflection over protocol requirements — `PolicyEngineTests.swift:566-580` reflects over *stored
fields* of a struct, which a protocol does not have. The equivalent that actually fails on a new
requirement is a source-shape test: read `Sources/BaseKit/AgentActionPerforming.swift` via
`#filePath`, regex `func (agent[A-Za-z]+)\(`, and compare against the frozen set
`{agentOpenTab, agentAttributeTab, agentReclaimTabs, agentNavigate, agentCloseTab, agentSetPinned,
agentMoveTab}`, and the same check on `AgentPageActing.swift` (exactly `agentClick`,
`agentTypeText`). Add the reachability half: every name in `ToolCatalog.acting` must map to a verb (the
catalogue freeze already exists at `ToolCatalogTests.swift:275-288`). Do **not** derive the verb list
from `AgentActivityModel.swift:255-274`; that switch names `scroll`, `press_key` and `screenshot`,
none of which are tools.

### 2. The five behaviours

**Auto-appearing session bar — violation.** A session connecting is enough to show it:
`AgentSurfaceHost.swift:1377` → `AgentActivityModel.swift:59-67` → `hasAgentSessionBarContent`
(`AgentActivityModel.swift:245-247`) → `BrowserRootView.swift:44-46`. The bar then renders
`currentActivityLine`, which resolves a tab's `displayTitle` (`AgentActivityModel.swift:229-242`,
`:273-274`) — page-authored text, unprompted. That breaches D1 (pull only) and D2 (content-free).
Minimal fix: the bar is shown only when the person opens it; what remains always-on is a count dot
in the existing status bar (`BrowserRootView.swift:754-790`) with no title, no session name, no
activity line. Do not delete `AgentSessionBar`; it becomes the inbox body.

**Omnibox rewrite — violation, conditional on viewing the agent space.** Two write sites guard only
on "is this the active pane": `BrowserController.swift:804-806` (agent `navigate`) and `:2021-2023`
(engine tick). If the person has revealed the agent space and is looking at the agent's tab, the
agent's navigation rewrites the address bar, and can clobber a half-typed address. Fix: one
`syncOmnibox(itemID:origin:)` used by every site; it refuses `origin == .agent` and refuses when
`omniboxText != lastProgrammaticOmniboxWrite` (the field is dirty). This is testable without AppKit
focus, which is why the dirty-check is preferred over `isEditingText` (`:505-508`).

**Reclaim emptying the pane set — violation.** `agentCloseTab` is correct: it computes
`enforcement = space.id == activeSpace?.id` (`:2438`). `agentReclaimTabs` passes
`enforcingLastPaneRule: false` unconditionally (`:2459`), and `AgentReclaimTests.swift:49-59`
*asserts* `controller.panes.isEmpty` on a user space — the violation is currently encoded as a
passing test. Fix: the same `enforcement` computation in reclaim, plus skip any item currently shown
in the active pane of the active space. Rewrite that test to the invariant, and add the positive case
(reclaim still empties a background agent space).

**Cursor ring — not a literal D7 breach, still wrong.** Cursors are only recorded for agent-space
items (`requireAgentItem`, `:2507-2510`), and agent tabs only render when the person selects the
agent space (`SidebarView.swift:254-258`), so the ring never appears on a page the person did not
summon. But it persists until the next load (`BrowserController.swift:1972-1974`), so after a scroll
it points at nothing while still reading as a claim about the live page. Fix (D7 "confined"): draw
only while the agent space is the active space, clear on leaving it (hook `select(space:)`,
`:1593-1607`) and on the person's next click/scroll in that pane. The sidebar dot
(`SidebarView.swift:250-274`) remains the persistent signal. Removal is the fallback if the
clear-on-interaction hook proves unreliable.

**AGENT group in the sidebar — violation, but not the one named.** `agentSetPinned` / `agentMoveTab`
cannot touch a person's tab, so the person's own order is safe. The group itself
(`SidebarView.swift:222-244`) appears as soon as the agent opens anything and shows page titles
cross-space. Fix: header with a count only; rows behind a person-opened disclosure; the count is the
alert.

### 3. Provenance (D9)

Two vocabularies exist and must stay in lockstep: `ToolProvenance` (`ToolCatalog.swift:11-16`) and
`AgentEventProvenance` (`AgentEvents.swift:96-101`). Add to both:

```swift
case personAuthorizedPixels   // "person_authorized_pixels" — a capture the person asked for
case agentArtifact            // "agent_artifact" — agent-authored text, a claim
```

A test asserts the two `CaseIterable` sets are equal, which is the only thing that stops the
duplicate from drifting. `ToolResult.provenance` becomes `Set<ToolProvenance>` with a documented
precedence (`pageContent > personAuthorizedPixels > agentArtifact > appState`) exposed as
`provenanceWorst`; the wire keeps `"provenance"` as that single string for old clients and adds
`"provenance_classes"` as a sorted array. The set is normative; the string is a courtesy.

`ToolDescriptor.returnsPageContent: Bool` (`ToolCatalog.swift:61`) becomes
`returnsProvenance: Set<ToolProvenance>`; `returnsPageContent` survives as a computed property so
`CapabilityPayload` (`BrowserSnapshot.swift:354`, `:1113-1117`) keeps its existing key, with a test
that the two agree. Threading: all 18 `ToolResult(` sites in `BrowserSnapshot.swift` and the 4 in
`AgentSurfaceHost.swift`; `AgentEvent.provenance` (`AgentEvents.swift:84-91`) and
`notificationJSON` (`AgentEventBroadcast.swift:94-150`). The existing `PolicyRequest` guard already
forbids a `provenance` field (`PolicyEngineTests.swift:574`); extend that list with `pixels` and
`artifact` so the new vocabulary cannot leak into a policy decision either.

Agent text currently rides unlabelled in `AgentRequest.prompt` (`AgentActivity.swift:151-184`) and
`AgentStatusUpdate.text` (`:105-115`); both are shown as if the browser observed them. They must
render with an "agent's claim" marker, not app-state styling.

### 4. Audit

`AuditEntry` (`AuditLog.swift:26-56`) records no initiator, so a person-initiated turn and an agent
call are indistinguishable after the fact. Add:

```swift
public enum Initiator: String, Codable, Sendable { case person, agent, system }
public var initiator: Initiator          // tolerant decode: absent → .agent
public var source: String?               // "selection" | "element" | "region" | tool name
public var capture: CaptureRecord?       // mediaType, byteCount, digest — never bytes
```

Old lines decode as `.agent` because every line written so far *was* an agent call; that default is
stated in the type, not inferred. Extend `CodingKeys` (`:106-113`), `init(from:)` (`:115-131`) and
`encode` (`:133-141`). Capture digest convention, mirroring `digest(tool:arguments:)` (`:91-99`):

```
hex(SHA256("crab-capture-v1\0" + mediaType + "\0" + decimal(byteCount) + "\0" + bytes))
```

The byte count is inside the domain string, so a truncated capture cannot hash the same as a
shorter one that happens to share a prefix. The record stores media type, byte count and digest; the
bytes never enter the log, same argument as `:8-25`. State plainly that a capture digest is a
correlation id, not a MAC (`:79-81`).

### 5. Tests

New tests go in `FeaturesTests` (controller/view invariants) and `AgentSurfaceTests` (catalogue,
provenance, audit) — targets already declared at `Package.swift:83-113`; no new target is needed.
Style is the positive+negative pair of `AgentScopeTests.swift:118-132`: a refusal test beside a
control proving the same verb still works, so a boundary that bans everything cannot pass.

The no-context-change test mirrors `NewTabFocusTests.swift:46-84`. A test-only `ViewSignature`
captures `(activeSpaceID, activePaneID, activeItemID, omniboxText, omniboxFocusRequest,
revealRequestToken, ordered item ids per tier, selection, pane ids)`. Run every agent verb against an
agent tab, assert equality before/after; then assert a person command (`cmd.newTab`) *does* change it,
which proves the signature can detect movement. Honest limit: scroll position lives in the engine,
not the model, so this test cannot see it — the mitigation is scope (agents only touch agent-space
tabs) and it should be named as a residual, not claimed as coverage.

The gate needs its own failing case: `scripts/no-ambush-selftest.sh` writes a temporary fixture with
a planted `focusAddressBar()` inside an agent extension block and asserts exit 1, then runs the real
tree and asserts exit 0. A gate that has never failed is a gate that has never been tested.

### 6. Rollout

Four waves, each independently shippable. D6 is satisfied before any surface row: Wave 1 is the gate
and the verb freeze only.

## Backlog

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| W30 | Write `scripts/check-no-ambush.sh`: region-scoped forbidden-call scan, person allow-list, empty baseline with stale-entry failure | general | large | — | Script exits 0 on the current tree, exits 1 on a planted `focusAddressBar()` in an agent extension block, and prints the number of files and extension blocks checked |
| W31 | Wire the gate into `scripts/check.sh` as a step between engine seam and build | general | fast | W30 | `./scripts/check.sh` runs the new step first and a deliberate violation fails the run before `swift build` starts |
| W32 | Write `scripts/no-ambush-selftest.sh` and make it part of the gate step | general | mid | W30, W31 | Self-test asserts both the failing fixture and the clean tree; it fails if either assertion inverts |
| W33 | Add `AgentVerbSurfaceTests.swift` freezing the `AgentActionPerforming` and `AgentPageActing` verb sets and mapping each acting tool to a verb | general | mid | — | Test fails when a verb is added, renamed or removed on either protocol; it fails when a tool in `ToolCatalog.acting` has no verb |
| W34 | Replace the auto-shown session bar with a content-free count dot in the status bar; make the bar person-opened | general | mid | W31 | The model exposes `agentAttentionCount: Int` and `isAgentInboxOpen: Bool`; connecting a session leaves `isAgentInboxOpen == false` and the always-on indicator carries no string from the activity model |
| W35 | Collapse the AGENT sidebar group behind a person-opened disclosure showing a count only | general | mid | W31 | With agent tabs open and no person action, no agent row or title is visible; a test asserts the disclosure defaults closed |
| W36 | Confine the cursor ring: draw only in the active agent space, clear on leaving it and on person interaction | general | mid | W31 | Ring absent after `select(space:)` away from the agent space; ring absent after a person click in the pane; existing cursor tests updated, not deleted |
| W37 | Route every omnibox write through `syncOmnibox(itemID:origin:)` refusing agent origin and a dirty field | general | mid | W31 | Agent `navigate` on the visible agent tab leaves `omniboxText` unchanged; a person navigation still updates it; a dirty-field test passes |
| W38 | Make `agentReclaimTabs` honour the last-pane rule on screen and skip the item in the active pane | general | mid | W31 | Reclaim while viewing the agent space leaves the shown tab and pane intact; `AgentReclaimTests.swift:49-59` is rewritten to the invariant; background reclaim still empties the space |
| W39 | Add the `ViewSignature` test suite asserting no agent verb changes the person's view, with a person-command positive control | general | mid | W34, W35, W36, W37, W38 | All agent verbs leave the signature equal; `cmd.newTab` changes it; the file names scroll as an uncovered residual |
| W40 | Add `personAuthorizedPixels` and `agentArtifact` to both provenance enums, with a cross-enum equality test | general | mid | W33 | `CaseIterable` sets are equal across `ToolProvenance` and `AgentEventProvenance`; wire raw values are asserted, not defaulted |
| W41 | Replace `ToolDescriptor.returnsPageContent: Bool` with `returnsProvenance: Set<ToolProvenance>`, keeping the derived Bool | general | mid | W40 | Every descriptor states a non-empty set; `CapabilityPayload` still emits `returns_page_content` and the two agree in a test |
| W42 | Thread the provenance set through all `ToolResult` sites in `BrowserSnapshot.swift` and `AgentSurfaceHost.swift` | general | large | W41 | A table test enumerates each snapshot function to its expected set; a source scan fails if any `ToolResult(` literal omits `provenance` |
| W43 | Emit `provenance_classes` alongside the single `provenance` string on the tool-result and event wire, with a golden JSON test | general | mid | W42 | Golden JSON shows both keys sorted and stable; an old-shape client test reads only `provenance` and still parses |
| W44 | Label agent-authored text as a claim in the request card and activity line | general | mid | W40 | `AgentClaim.label(for:)` is the only string either surface renders for agent text; a test asserts both call sites use it and that its output is distinct from the app-state label |
| W45 | Add `initiator` and `source` to `AuditEntry` with tolerant decoding of old lines | general | mid | — | Round-trip test passes; a hand-written pre-change line decodes as `.agent`; `CodingKeys`, `init(from:)` and `encode` all carry the fields |
| W46 | Add the capture record and `crab-capture-v1` digest convention, storing media type, byte count and digest only | general | mid | W45 | Two identical captures digest equal; a one-byte change differs; a test asserts no byte payload can reach the encoded line |
| W47 | Document the invariant, the gate, the provenance classes and the audit initiator in `AGENT-SURFACE.md`; update the README gate line | general | fast | W31, W43, W45 | README names every gate `check.sh` runs; the doc's provenance section lists four classes and the audit section names the initiator field |

## Waves

**Wave 1 — the gate that can fail (W30, W31, W32, W33).** Nothing user-visible changes. At the end,
a new agent-reachable call to `activate(pane:)`, `select(space:)`, `select(item:)`,
`focusAddressBar()` or `revealActiveTab()` fails `./scripts/check.sh`, and adding a verb to
`AgentActionPerforming` fails a test. This is the D6 precondition for every later row.

**Wave 2 — nothing moves (W34–W39).** At the end, a person can connect an agent, let it open,
navigate, close, pin and move tabs, and their active space, pane, tab, omnibox text, sidebar order,
selection and focus are unchanged; agent activity is visible only behind a surface they opened.

**Wave 3 — labels (W40–W44).** At the end, a client can distinguish app state, page text, a
person-authorized capture and an agent claim, and a person sees agent text marked as a claim rather
than as something the browser observed.

**Wave 4 — the record (W45–W47).** At the end, every person-initiated turn and every capture is
audited with an initiator, a source and a byte digest, old log lines still load, and the docs describe
the gate and the vocabulary that now exist.

## Risks & backout

| Risk | Why it bites here | Mitigation | Backout |
|------|------------------|------------|---------|
| Pixel egress | A capture leaves the machine; D14 defers the feature but D9 must be ready | Provenance class exists before any capture path; audit records digest, byte count and media type only | No capture API ships in these waves; the class is inert until a capture row lands |
| Provenance laundering of agent text | Agent text is trusted-as-agent but unverified, and the session bar renders it beside page titles | `agentArtifact` class plus the claim marker (W44); the wire carries the class set, not a single worst value | Revert W44 alone; the enum cases are additive and unused by old clients |
| Sampling unsupported in real clients | D3 targets `sampling/createMessage`; many stdio clients do not implement it | Not solved here; D13's tool-pull contract is the fallback, and the audit/provenance shapes are transport-neutral | No dependency on sampling in this workstream |
| Invisible background work | Removing the auto bar makes "the agent did something" easier to miss | The count dot is content-free but always visible; the sidebar count and the inbox badge are the second signal | Re-enable the bar behind a setting only if the dot proves insufficient; that reopens D2 |
| Schema rollback | D4 adds durable review items; `WorkspaceSchema.current = 4` refuses unknown versions (`WorkspaceStore.swift:26-45, :70-90`) | Review items live in their own store, not `workspace.json`, so a rollback does not corrupt the workspace | Delete the review store file; the workspace file is untouched, so an older build still loads |
| Gate gives false confidence | The scan is lexical and region-scoped; indirect effects (omnibox, reclaim) pass it | W39's signature test is the second net; the script header states the limit | If a false negative is found, add the site to the scan set and a signature assertion in the same change |
| Baseline rot | A `path:symbol` baseline that silently stops matching would hide a violation | Gate fails on a stale entry; baseline lands empty | Delete the file; the allow-list is the only exemption |
