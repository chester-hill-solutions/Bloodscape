# crab-browser — independent security review of the agent boundary

> **Reconciliation status (2026-11-23):** Historical AI-conducted review (**2026-10-23**) of
> the retired Swift agent boundary (`Sources/AgentSurface`, `d790af88`). A matching review of
> the live Rust boundary (`rust/crab-agent`, `rust/crab-cef`, `rust/crab-headless`,
> `shell-control.sock`, plus the `data:text/html,<script>` finding from `.plan/kitesurf.md`)
> and an independent human security review are tracked in [MASTER-PLAN.md](MASTER-PLAN.md) §3
> R5/R6 and §9.

**Scope:** the tier-1 (Unix-socket) and tier-2 (loopback HTTP) agent surface — the authorization
boundary (L0 policy, session grants), the transport's four non-negotiables, the audit log (L4), and
the one page-content verb (`get_page_text`).

**Reviewer:** an AI agent, not the author, and not a human security firm. That is a *different* pair
of eyes from the one that wrote the code — which is the part M5's exit criteria actually ask for —
but it is the same class of tool, and it is stated here so a reader can weigh it rather than assume
it. A human review is still owed.

**Date:** 2026-10-23. **Reviewed at:** `e36c223` (+ the two findings the review produced, below).

**Method.** Static reading of the boundary sources and their tests, plus re-running the existing
end-to-end transport tests. The four non-negotiables are *already* verified against a real socket by
`Tests/AgentSurfaceTests/LoopbackHTTPTransportTests.swift`, so this review re-ran them rather than
re-arguing them (`swift test --filter LoopbackHTTPTransportTests`). Where a finding is a code-path
fact — the grant's profile binding, the scope of the acting verbs — it is turned into a test in
`Tests/FeaturesTests/AgentScopeTests.swift`, because the project's own experience is that a rule
which passes its own tests while protecting nothing is the recurring failure mode, and the only
antidote is an assertion that fails when the rule is absent.

**Verdict.** The transport is in good shape; the boundary that the transport *carries* was not yet
the boundary the docs described. Two High findings, neither a bug in the L0 engine — the engine is
correct — but in how the broker **bound and scoped** what the engine was asked about. **Both have
since been fixed** (see *Resolution* below); the findings are kept as written, because a review that
quietly rewrites itself after the fact is not a record of anything.

| # | Severity | Finding | Status |
|---|---|---|---|
| SR-1 | **High** | The session grant is bound to the **user's** profile, inverting L0's per-profile rule | **Fixed** |
| SR-2 | **High** | `act:tabs(own)`'s `(own)` is **not enforced** — the tab verbs act on any tab, the user's included | **Fixed** |
| SR-3 | Medium | Tier-2 sessions never expire; the 4-slot table can be held permanently | **Fixed** |
| SR-4 | Low | The page-read relay matches by nonce only, not by the delivering browser | **Fixed** |
| SR-5 | Info | The acting grant is minted for every call, on both transports, with no approval step | Intended (§6); recorded |
| SR-6 | Info | `get_page_text` output is entirely page-controlled | Intended; the label is load-bearing |
| SR-7 | Low | `list_windows`/`get_active_context` projected another profile's page-authored **title** | **Fixed** |
| SR-8 | Low | A stopped tier-1 listener could `unlink` a **newer** listener's socket path (found via a flaky gate) | **Fixed** |
| SR-9 | Medium | **History is not scoped by profile** — an agent could enumerate the user's browsing history, and the agent's browsing landed in the user's history | **Fixed** |

**Resolution of the High findings.** Both were fixed together — as the review argued they had to
be — in the change this document now sits beside. The grant is bound to the agent's profile (the
broker's grant is now `AgentSurfaceHost.sessionGrant(for:transport:)`, a function precisely so the
wiring is testable); the target profile is resolved from the model for any call naming a `tab_id` or
`space_id` (so L0's rule 3 actually runs); the acting verbs and the page read refuse a tab outside the
agent's own space; and `list_tabs` defaults to the agent's profile. The regression tests are
`Tests/FeaturesTests/AgentScopeTests.swift` and `Tests/AgentSurfaceTests/AgentScopeWiringTests.swift` —
the latter asserting the broker's *inputs* to the engine, which is the thing the engine's own tests
could not see.

**And the three that remained.** A follow-up pass closed **SR-3** (an idle-session TTL, so a crashed
client's slot comes back), **SR-7** (page-authored titles are no longer projected from a window or
space outside the session's profile), and **SR-8** (a tier-1 socket-path race, found when a flaky gate
was chased rather than re-run). **SR-4 was left open then, and is now fixed too** — and the reason it
waited turned out to be worth recording, because it was half wrong. The original reason was that its
fix is a defence-in-depth check inside `CefEngine`, which has no test target, and that adding one would
drag CEF into a suite the package keeps CEF-free on purpose. The first half was true and the second was
not: the *matching* is CEF-free, so it could move **above** the CEF boundary, into `EngineBridge`, where a
test target already reaches it (`ConsoleReportRelayTests`). The check was not deferred forever; it was
deferred until it was worth moving, and the move is what the pipeline row asked for. It was never
exploitable as written — another tab cannot learn a live nonce — so this remains defence in depth, not a
hole that was open.

---

## SR-1 — the acting grant is bound to the user's profile (High)

**Where:** `Sources/AgentSurface/AgentSurfaceHost.swift:437,447`

```swift
guard let profileID = state.workspace.defaultProfileID else { … }   // 437
let grant = SessionGrant.acting(profileID: profileID, transport: transport)  // 447
```

**What is wrong.** `Workspace.defaultProfileID` is documented, in the same file, as the profile that
agent sessions must *never* be bound to:

```swift
/// The default profile, i.e. the first non-agent, non-incognito one.
/// Agent sessions must never resolve to this (`AGENT-SURFACE.md` §6) …
public var defaultProfileID: EngineProfileID? { profiles.first { !$0.isAgentProfile && !$0.isIncognito }?.id ?? … }
```
— `Sources/BaseKit/Workspace.swift:238-244`

The broker uses exactly that accessor. So the session is bound to the user's profile, and L0's rule 3
— the rule whose whole job is to keep a session out of another profile — is installed **backwards**:
it *denies* a call naming the agent's own profile and *permits* one naming the user's. It is not
merely a no-op; it is an inverted gate.

**Why the tests did not catch it.** `PolicyEngineTests` construct the grant themselves, always with
`agentProfile` (`Tests/AgentSurfaceTests/PolicyEngineTests.swift:19`), and then assert that naming the
user's profile is denied (`…:108`). The engine behaves exactly as those tests say — *given a grant
bound to the agent's profile*. Nothing tests that the **broker** binds it that way. This is the
project's own named failure mode: a rule that passes its own tests and protects nothing, because the
thing under test was the rule and the thing that was wrong was the wiring.

**Impact.** Until SR-2 is also fixed, the practical reach is bounded by SR-2 (which already allows the
user's tabs). Once SR-2 is fixed by resolving a target's profile and passing it as
`targetProfileID`, SR-1 becomes the difference between "the user's profile is refused" and "the user's
profile is the *only* profile allowed". The two must be fixed together, and SR-1 first.

**Fix.** Bind the grant to `state.workspace.agentProfileID` (the accessor that exists for this), and
fail closed when it is absent. Add a test that asserts the broker's grant, not just the engine's.

---

## SR-2 — `act:tabs(own)` does not enforce `(own)` (High)

**Where:** `Sources/Features/BrowserController.swift:1443-1478, 1500-1523`

```swift
public func agentNavigate(itemID: SidebarItemID, to url: URL) throws {
    guard workspace.item(itemID) != nil else { throw AgentActionError.noSuchItem(itemID) }
    navigate(itemID: itemID, to: url)
}
public func agentCloseTab(itemID:)  … guard workspace.item(itemID) != nil …
public func agentSetPinned(itemID:) … guard let space = workspace.spaceContaining(item: itemID) …
public func agentMoveTab(itemID:)   … guard workspace.item(itemID) != nil …
public func agentPageText(itemID:)  … guard workspace.item(itemID) != nil …
```

**What is wrong.** Every acting/reading verb except `open_tab` checks only that the tab **exists**.
None checks that it belongs to the agent's space/profile. `agentOpenTab` is the sole verb that
enforces the boundary (`…:1415-1418`, refusing a `space_id` outside the agent's own space) — and that
is exactly why it looks enforced: the one verb an auditor is most likely to read is the one that is
correct.

The consequence is concrete: a session holding the default acting grant can `navigate` a tab in the
user's logged-in profile to an attacker-chosen URL, `close_tab` (archive) it, `pin_tab`/`move_tab`
it, or `get_page_text` it. And `list_tabs` with no filter returns the **user's** tabs — titles and
URLs, labelled `provenance: pageContent` — so the read side is already cross-profile.

**This is a documented gap, not a surprise.** `AGENT-SURFACE.md` §6 says so in the second person:
*"the tools are not scoped to the agent's profile … a session can read and drive the user's tabs."*
What this review adds is that the capability's name **overstates what is enforced** — a grant called
`act:tabs(own)` whose `(own)` is advisory is worse than one named for the truth, because "which tabs
may be touched" reads as settled. `PolicyEngine`'s own comment (`PolicyEngine.swift:260-263`) points
at where the missing check was meant to live: *"keeping the call to the session's own tabs is the
host's job when it resolves a target."* No such resolution exists.

**Fix.** In the controller, resolve the target item's space and refuse anything not in the agent's
space, with a typed error (`AgentActionError.foreignItem` or a name that says *scope*); and pass that
resolved profile as `PolicyRequest.targetProfileID` so L0's rule 3 becomes reachable. Then unwrap the
`withKnownIssue` markers in `Tests/FeaturesTests/AgentScopeTests.swift`.

**Encoded as a ratchet, and the ratchet fired.** `Tests/FeaturesTests/AgentScopeTests.swift` asserts
the boundary — navigate/close/pin/move/read on the user's tab must each throw `foreignItem`
*specifically*, so a refusal for an unrelated reason cannot pass as a scope fix — plus the positive
control that the same verbs still work on the agent's own tab. It was written under `withKnownIssue`
while the gap was open; because swift-testing fails a known issue that does not fire, enforcing the
boundary turned it red until the wrappers were removed, which is what happened in this change.

---

## SR-3 — tier-2 sessions never expire (Medium)

**Where:** `Sources/AgentSurface/AgentToken.swift:78-98, 117-123, 129-140`

`HTTPSessionTable.Record` carries `createdAt`, and nothing ever reads it. Sessions are removed only by
an explicit `DELETE /mcp`, the kill switch, or process exit. With `maxSessions = 4` and no TTL, a
client that crashes without `DELETE` — which §note in `FIELD-NOTES-2` F6 shows is the *normal* case
across a rebuild — permanently consumes a slot. Four such clients, or one attacker who can hold the
token, fill the table and every further `initialize` returns 429 until a restart.

**Impact:** low-certainty, low-severity denial of service, and it needs the token — but it is the one
place where a *transient* client leaves *permanent* server state, and the fix is small.

**Fix (in).** An idle TTL on the table: `HTTPSessionTable` now tracks `lastSeenAt` and exposes
`reap(now:)`, called at the top of `LoopbackHTTPServer.route` before the request is judged — so a slot
freed by a dead client is available to this one rather than surfacing as a phantom 429. The reap is a
mutation kept *out* of `policy(for:)`, which the validator calls as a pure read. Tested in
`AgentHTTPBoundaryTests` (`idleSessionsExpire`, `activeSessionsSurvive`, `ttlMeasuresIdleness`) — the
second and third matter most: expiring a *live* client would be a worse failure than the leak.

---

## SR-4 — the page-read relay matches by nonce, not by delivering browser (Low)

**Where:** `Sources/CefEngine/CefEngineTab.swift:199-208` → `Sources/CefEngine/CefPageTextRelay.swift:146-174`

`didReceiveConsoleMessage` calls `CefPageTextRelay.shared.deliver(report)` with **no tab identity**,
and `deliver` looks the pending read up by `report.nonce` alone. The relay's header says *"routing is
structural … a page cannot make its text answer another tab's read, because the callback never leaves
its own tab"* — and the *delivery* is indeed per-browser. But the **matching** is process-global, so
the cross-tab guarantee rests entirely on the nonce (`UUID().uuidString`, `CefEngineTab.swift:76`)
being unguessable — ~122 bits, adequate today, and a weaker footing than the comment implies.

**Not exploitable as written** (a page cannot learn another tab's live nonce), which is why this is Low
and defence-in-depth, not a hole. The fix is to pass the reporting tab into `deliver` and assert it
owns the pending read, so the nonce is a second factor rather than the only one.

**Fixed.** The matching now takes **both** factors, and it moved above the CEF boundary so a test can hold
it. The relay table is `EngineBridge/ConsoleReportRelay.swift` — `expect(_:from:transform:)` records the tab a
read was issued for, and `deliver(nonce:from:value:)` accepts a report only when its nonce matches **and** it
arrived from that tab; a mismatch drops the report without touching the pending read, so the real answer still
lands. Every console read goes through it: the page-text relay supplies its byte cap as the per-entry
`transform`, and the distilled/element/box/selector relays pass the identity. `CefEngineTab` now passes its own
`id` at both ends (`expect(…, from: id)` / `deliver(…, from: id)`).

Two details are worth stating rather than leaving to be inferred from the diff. First, the fix covers **every**
console-channel read, not only the page-text one this finding scoped: the same nonce-only matching was in the
generic relay all four JSON reads share, so fixing one and leaving the others would have been the
"one verb looks enforced" mistake SR-2 named. Second, the review's own note — *"its fix is a defence-in-depth
check inside `CefEngine`, which has no test target"* — was accurate about the code and wrong about the
conclusion: the matching never needed CEF, so the honest move was to move it, not to defer it until `CefEngine`
grew a test surface that would drag CEF in. `Tests/BaseKitTests/ConsoleReportRelayTests.swift` is the
regression, and it asserts the case that matters — a report with the right nonce from the wrong tab is dropped
**and** the read survives for its real answer — so an implementation that dropped the *read* on a mismatched
delivery, rather than just the report, would fail it.

---

## SR-5 — the acting grant is minted unconditionally, on both transports (Info, intended)

`AgentSurfaceHost.call` mints `SessionGrant.acting` for every call regardless of transport or user
approval (`…:447`). `AGENT-SURFACE.md` §6 states this deliberately — *"A local agent that connects can
change this browser. There is no confirmation prompt."* Recorded here only so the composite is
explicit: because the Unix socket's access control is filesystem mode `0600`
(`UnixSocketChannel.swift:246`), SR-2's blast radius is *any local process running as the same user*,
not merely an approved client.

## SR-6 — `get_page_text` output is entirely page-controlled (Info, intended)

The read returns `innerText` from the page's own console, and a page may hook `console.log`. So a page
can substitute or withhold the text for its **own** read (it cannot reach another tab's read — SR-4).
Because the page is the origin of that text, this is not a defect: it is what `provenance:
pageContent` on the envelope is *for*, and the reason `note` never carries page text and the audit log
records an argument digest. Recorded so the label is understood as load-bearing rather than
decorative: any future caller that treats a `get_page_text` body as instructions has been handed the
attack by us.

---

## SR-7 — enumeration projected another profile's page title (Low, fixed)

**Where:** `Sources/AgentSurface/BrowserSnapshot.swift` — `windows` / `activeContext`, via
`windowPayload` and the active-entry projection.

`list_windows` labels each window with its active tab's **title**, and `get_active_context` returns the
active entry's title and URL. Both are page-authored, and both were projected regardless of which
profile owned the space — so an agent bound to its own profile could still read the *title of the page
the user is on*. The window/space/pane structure is browser state and stays (an agent may know the
browser has windows); the page-authored fields are now withheld when the active space is not the
session's, and `provenance` drops to `.appState` when nothing page-authored remains, rather than
over-claiming `.pageContent`. Tested in `BrowserSnapshotTests`
(`testListWindowsWithholdsALabelFromAnotherProfile`, `testActiveContextWithholdsTheEntryOfAnotherProfile`,
`testListWindowsWithNoVisibleProfileReportsAppState`).

## SR-8 — a stopped listener could delete a live listener's socket (Low, fixed)

**Where:** `Sources/AgentSurface/UnixSocketChannel.swift` — `UnixSocketListener`'s cancel handler.

Found by chasing a **flaky gate** rather than re-running it. The cancel handler runs asynchronously on
the listener's queue and used to `unlink(self.path)` unconditionally. A rebind on another thread (its
init does `unlink`-then-`bind`) can complete first, so the *old* listener would then delete the **new**
listener's socket file. In production the shape is a rapid stop/start leaving the socket path gone while
the listener runs — the discovery file pointing at a socket that is not there. The fix compares the
path's inode against the closed socket's (`fstat` before close, `lstat` after) and unlinks only when the
path is still ours; the test now flushes the cancel handler so the race is exercised deterministically
instead of occasionally. This is the class of defect the project treats as worse than a missing gate: a
test that fails for a reason other than the code being wrong teaches people to re-run.

---

## SR-9 — history is not scoped by profile (Medium, fixed)

**Where:** `BrowserController.recordVisit` (called from `engineTab(_:didUpdate:)` on every settled load),
and `BrowserSnapshot.history` reached from `AgentSurfaceHost`'s `search_history` dispatch.

**What is wrong.** Visits are recorded into **one global** `HistoryStore` regardless of which profile the
tab belonged to, and `search_history` reads that store with **no profile filter**. Two consequences, and
they run in opposite directions:

- an agent bound to its own profile can **enumerate the user's browsing history** with `search_history` —
  the same class of reach SR-1/SR-2/SR-7 closed for tabs, titles and URLs; and
- an agent's own browsing is written into the **user's** history, so the record the person reads is no
  longer only their own.

**Why this review missed it, which is the interesting part.** §6 *does* discuss `search_history` — under
"never expose secrets", where it rules on the field's **contents** ("titles/URLs/timestamps, never
payloads"). It considered *laundering* and not *scoping*. The profile-scoping findings were all about tabs,
where a profile is a property of the space that owns the tab; a history entry has no profile field at all,
so there was nothing to scope by and no question was asked.

**Impact.** Medium-to-high, and it needs no missing capability: `read:sidebar` is held by every session,
and it is the capability that reaches history. `get_page_text` was scoped because its capability is
`read:page`; history had no equivalent boundary drawn around it.

**Fix direction — and it is a decision, not just a patch.** Either

- give a recorded visit the profile it happened in and filter `search_history` to the session's profile
  (which also stops the agent's browsing polluting the person's history), or
- decide deliberately that history is *shared*, and say so in §6 with the reason.

The second is a legitimate answer; leaving it implicit is not, because the current behaviour contradicts
the spirit of locked decision 4. Either way `read:sidebar` looks too broad for history, and a narrower
capability may want to exist.

**Fixed — and the fix has two halves, because the finding had two.** One is *scoping* the read, the other
is *not writing the row at all*:

- **An incognito profile writes nothing.** The agent's profile is incognito by construction, so this single
  guard is what keeps the agent's browsing out of the person's history file — and it is the ordinary
  browser rule rather than a special case, since being written to disk is precisely what incognito exists
  to prevent. It also restores a claim the profile-isolation work made elsewhere: **nothing about an agent
  profile reaches disk.**
- **A visit records the profile that made it**, and `search_history` reads only the session's own
  (`HistoryStore.recent(limit:inProfile:)` / `search(_:limit:inProfile:)`, reached from
  `BrowserSnapshot.history(_:query:limit:profileID:)`, whose profile argument is **required** so a caller
  cannot reach the unscoped answer by simply omitting it). Two profiles visiting one address are now two
  entries, because they are two facts — a shared row would let the second visit overwrite the first's
  attribution, which is how a scoped reader ends up being shown somebody else's page under its own name.
- **Unattributed rows are visible to nobody.** `profileID` is optional, and a `history.json` written
  before this has no such key: it **decodes** (so an upgrade cannot fail to start), and what it decodes to
  belongs to no one, so a scoped read returns nothing rather than guessing. The safe direction is the one
  that cannot leak, and the person's own unscoped view keeps the row — this is not a migration that
  deletes anything.

The asymmetry is deliberate and worth stating plainly: **the person sees every recorded visit; a session
sees only its own.** That is the right way round — seeing what ran on your machine is the owner's
prerogative — and it matters because `search_history` is reached through `read:sidebar`, a capability
every session holds.

**Verified in the register's own terms.** `HistoryTests` covers the store's attribution, the
two-profiles-one-URL case, and a legacy file with no `profileID` key decoding as unattributed.
`BrowserSnapshotTests` covers the scoped read both ways. `HistoryScopingTests` covers the **rule where it
lives** — that an incognito profile's settled load writes nothing while a person's does — which is not
provable at the store, because the store faithfully records whatever it is handed. And
`AgentScopeWiringTests` asserts the scoping against `grant.profileID`, the exact value `dispatch` passes,
rather than a profile the test picked — the mistake SR-1's own regression tests exist to prevent.

**Not verified live.** No build was launched: this is the suite, not observation. Two things remain
honest limits rather than bugs: the scoping is a single call-site argument, and `read:sidebar` is still a
broader capability than the one piece of data it now guards, so a narrower one may want to exist.

---

## SR-10 — profile confidentiality is filesystem confidentiality (Info, non-goal)

**Where:** the whole profile boundary, from `SupportDirectory` to Chromium's profile encryption.

`FIELD-NOTES-4.md` F6 measured this, and it should be recorded here explicitly rather than left to be
rediscovered as a surprise: **a local process running as the same user can copy the support directory,
flip `remoteDebuggingEnabled` in `settings.json`, and launch a second instance against the copy.** The
copied profile stays authenticated, no Keychain prompt appears, and that instance's traffic never passes
through `PolicyEngine` or `AuditLog` — so the authorized surface's audit shows nothing while CDP does
everything the grant refuses. The measured sequence took about thirty seconds and required no exploit.

This is not a code defect and cannot be fixed in `PolicyEngine`. Chromium's profile encryption is not a
boundary against a process that can read the same files and execute the same binary; tightening the tool
catalogue does not change that. It is **the** reason SR-2's blast radius is "any local process running as
the same user", and it means the honest claim is:

> The per-profile and per-capability rules govern the **authorized agent surface**. They do not make the
> on-disk profile confidential from other processes of the same user; profile confidentiality is
> filesystem confidentiality, and macOS does not provide that between processes of one account.

Two things follow, both future work rather than present promises: discovery and the audit story should
make a second instance **visible** to the person (today it is not), and any claim that an agent "cannot
reach your logged-in identity" must be read as a statement about this app's surface, not about the
machine. `SECURITY-REVIEW.md` SR-5 already states the same limit from the grant's side.

---

## What was checked and held

Each of these was verified by reading the code and, where noted, by the end-to-end tests over a real
socket (`swift test --filter LoopbackHTTPTransportTests`):

- **Loopback only.** `bind` uses `INADDR_LOOPBACK` literally; the port is read back with
  `getsockname`, never assumed (`LoopbackHTTPServer.swift:368-402`).
- **Token required, constant-time compared.** 256 bits from `SecRandomCopyBytes`; comparison folds
  length and never returns early (`HTTPRequestValidator.swift:212-224`); redacted `description` so it
  cannot reach a log (`AgentToken.swift:55`); never written to the discovery file (tested:
  `AgentHTTPBoundaryTests.discoveryFileHasNoSecret`).
- **No CORS header, ever.** Response headers are an allowlist type, not a filter; the refusal
  vocabulary itself contains no `Access-Control-*` (`HTTPRequestValidator.swift:53-55`). Tested across
  success and every refusal path.
- **`Host` allowlist derived from the bound port** (`LoopbackHTTPServer.swift:415-420`) — DNS
  rebinding refused with 421, `healthz` included; a wrong port is a different host. Duplicate `Host`
  is a parse failure, not a collapse (`HTTPRequestParser.swift:272-277`).
- **No chunked bodies; no pipelining; `HTTP/1.0` refused; obs-fold refused.** `Transfer-Encoding` is
  refused on *presence*, `Content-Length` conflicts refused rather than resolved, and a second request
  in the buffer is refused rather than folded into the first body
  (`HTTPRequestParser.swift:289-325`, `LoopbackHTTPServer.swift:199-205`).
- **`Origin` handling.** Absent and `null` allowed, anything else refused (403) — and a present-but-
  unparseable `Origin` is refused rather than treated as absent (`HTTPRequestValidator.swift:247-252`).
- **Deny by default.** A tool with no declared capability is refused; an uncatalogued tool is refused;
  a caller's self-declared capability is cross-checked against the catalogue's, so a capability the
  caller picks is not an authorization (`PolicyEngine.swift:143-158`, `AgentSurfaceHost.swift:428-436`).
- **`file:` is a destination rule, not a tool-name rule** — `open_tab` to `file://` is denied exactly
  as `navigate` is, because the scheme resolves the required capability (`PolicyEngine.swift:230-246`).
- **L3 verbs never allow** — held or not, `navigate:file` and `execute:javascript` return
  `requireConfirmation`, and every caller treats not-`allow` as refusal (`PolicyEngine.swift:183-187`,
  `AgentSurfaceHost.swift:469-475`).
- **Audit log:** append-only (seek-to-end, never rewrite); argument **digest**, never values; transport
  recorded per line; denials recorded as well as successes; a torn final line is skipped, not fatal
  (`AuditLog.swift`). `targetIDs` are recorded verbatim, which is safe because ids are
  prefix-validated at the boundary (`ToolCatalog.swift:428-431`).
- **Tier-1 socket** is `chmod 0600` and unlinked on stop (`UnixSocketChannel.swift:246, 258`).
- **The event stream (`GET /mcp`) is held to the same four non-negotiables** — added when M5b's events
  landed, and checked on the *stream*, not only on short responses: it is loopback-only, it requires the
  token and a live session, it carries **no `Access-Control-*` header** (asserted directly on the stream
  head), and it refuses chunked *requests* exactly as the rest of the server does. It is bounded three
  ways against being the resource an attacker wants: a heartbeat, a maximum lifetime, and an immediate
  close on the kill switch or the session's `DELETE`. The one structural risk the roadmap flagged — a
  response outliving its request, against a transport whose shape is "one request per connection" — is
  reconciled by handing over a `dup` of the descriptor, so the connection still serves exactly one
  request; nothing about the accept loop, the framing or the no-pipelining rule changed.

## What was not reviewed

- CEF itself, the CEF/Swift bindings, and the tab-lifecycle/JS layer beyond the page-read relay.
- The app's own UI event handling and the command registry.
- **CDP (tier 3-ish).** Off by default and opt-in; it carries *no* token, *no* grant, and writes
  nothing to the audit log — by design, and `FIELD-NOTES-2.md` F2 records the cost of that. Not part of
  this boundary, but it is the surface an agent falls back to when the authorized one cannot do the
  task, so its existence is a standing argument for finishing the authorized one.
- Entitlements, sandboxing and the keychain credential path — blocked on the signing certificate
  (`SIGNING.md`), and unreachable without it.

## Reproduce

```sh
./scripts/check.sh                                   # all gates, including the transport's own tests
swift test --filter LoopbackHTTPTransportTests       # the four non-negotiables, over a real socket
swift test --filter AgentEvent                        # framing, fan-out, routing, and the stream itself
swift test --filter AgentScope                        # SR-1/SR-2 wiring and the acting-verb scope
```
