# browse (anomalyco/browse) — what crab should take

Mined from `github.com/anomalyco/browse` at `dev` v0.0.13 (`7a2cbd4`, shallow clone).
Source is ~56k lines of TypeScript across a Chromium extension (`src/`, MV3) and a
relay/MCP server (`cli/src/`, Bun + Effect). Read in full: relay core, session
manager, extension background, content script, CDP guardrails, execute realm,
secrets, redaction, journal, `cli/skills/browse/SKILL.md`, `test/`, `stress/`,
`scripts/`, and both CI workflows.

Companion document: `.plan/agent-benchmark.md` (the Stagehand-modelled eval plan).
This file is the input that plan was missing — §4 and §7 below say what changes in it.

---

## 0. The one-paragraph version

browse is the closest published implementation of the problem crab already ships a
solution to, and it is *architecturally the opposite choice*: browse is an extension
bolted onto the person's Chrome, driven by 19 tools whose real work happens inside one
`execute` that takes arbitrary Playwright code; crab is a browser of its own with 58
typed verbs and a capability model. That inversion explains almost every difference.
Browse therefore does not model "what a browser should do" — it models "how to be a
guest in someone else's browser", and four of its answers are better than ours because
of it: **a hand-off that is a registered, tab-scoped, cancellable wait rather than a
question**; **provenance as the sole ownership predicate** (was this tab opened by an
agent, or lent by the person); **an allowlist that changes its mind about who it is
policing depending on who owns the tab**; and **a per-session journal of what the agent
actually did, redacted before it is written**. Its tab-group choreography, its
extension-vs-relay safety split, and its "agents can't switch you" claim are the parts
not to take — the last of those is not even enforced where the README says it is
(§3). Recommendation: take the four primitives, refuse the rest, and fix one thing in
crab that browse exposed as a false comfort (§4).

---

## 1. What browse is, measured

| | browse | crab |
|---|---|---|
| Shape | MV3 extension in the person's Chrome + a local relay | Its own CEF browser on macOS |
| Agent surface | 19 MCP tools; real work in `execute` (agent-written Playwright/JS) | 58 typed MCP verbs |
| Execution model | `node:vm` realm with a proxy membrane over host objects | Swift, in-process; typed verbs only |
| Auth model | Per-browser pairing token, ECDH handshake | Per-session grant + capability enum |
| Ownership model | Inferred from gesture (`TabCleanup.isTracked`) | Stored per-tab, per-session (`act:tabs(own)`) |
| Audit | Per-session `journal.jsonl`, redacted | Digest-only audit log (`AuditLog.digest`) |
| Tests | ~480 cases, four fakes, five real-browser harnesses, manual stress VM | 2069 offline tests, 19 manual smokes |

The counts matter less than the shape: browse's 19 tools mean an agent has to *write
code* to do a task, which is why browse needs a sandbox, a membrane, a file-root
policy, a 2 s execution slice, and a catalogue of "your handle is stale" warnings.
Crab's 58 verbs pay a different price — a surface that must stay honest (hence
`ToolCatalog.unimplemented`, currently empty) — but never need any of that machinery.
**Nothing in §2 requires crab to adopt `execute`.** Every mechanism below is
expressible as state in the browser we already own, and is cheaper for us than it was
for them.

---

## 2. The four things to take

### 2.1 Provenance is the whole ownership model

browse stores no "owner" field on a tab. It stores one fact — *did an agent create this
tab?* — in `TabCleanup.isTracked(tabId)`, and every disposition decision is a branch on
it (`src/background/tab-cleanup.ts:4-8`):

> Only tabs an agent created are tracked (the relay's `tabs.create`); tabs the user
> shared are never closed. A tab is "touched" when an agent sends it a command or the
> user switches to it. A tab the user claims (pins, or drags out of the agent's group)
> is forgotten.

The handback rule is the same predicate (`grouping.ts:159-178`):
an agent-opened tab closes with its group; a *lent* tab only leaves the group; **a tab
in a group of the user's own is theirs and stays**.

Three properties are worth stealing, in order of value to crab:

1. **The person can take a tab back by an ordinary gesture.** Pinning it, or moving it
   out of the agent group, silently forgets it. No dialog, no revoke UI. Crab's
   `act:tabs(own)` is a grant-scoped ownership that the person can only change by
   withdrawing a capability — a heavier gesture for the same intent.
2. **Provenance, not current state, decides destruction.** Agent-opened tabs may be
   cleaned up on idle; lent tabs never are. This is the distinction crab's policy engine
   does not currently make — it checks "is this tab in the session's space" rather than
   "did we make this tab".
3. **Idle cleanup has three exemptions and they are exactly the states where a tab is
   load-bearing** (`src/background/agent-relay.ts:426`):

   > Never close a tab while its agent runs a script on it, waits for the user there, or
   > records it.

   `recordingTabs.has(tabId) || state === "waiting" || state === "running"`.

Crab has an analogue (`TabCleanup`-less, but the tab-close paths exist) yet no rule
stated this compactly. Written as a rule it becomes testable; written as a bug list it
does not.

**Take:** one explicit ownership **state machine** per tab, with named transitions
(created-by-agent, shared, taken-over, kept, session-ended, detained, idle, closed),
the person's gesture as the revoke, and cleanup exemptions keyed on "running /
awaiting person / recording" rather than on idle time alone.

Not a new field. Checking the code before writing this corrected the first draft:
crab already records the opening session (`agentAttributeTab(_:toSession:)`, guarded by
`isInAgentSpace`), already has a person's claim (`personControlledAgentTabs`,
`keptAgentTabs`), and already reclaims on session end with last-pane and active-pane
rules. The defect is that ownership is spread across **five** independent sources whose
interaction is defined nowhere, and that nothing reclaims on idleness. That is the
subject of the filed issue rather than a missing boolean.

### 2.2 Hand-off as a registered, tab-scoped, cancellable wait

This is the single strongest idea in the repo, and the one most easily misread as "we
already have `ask_user`". We do not have this.

Crab's `ask_user` blocks the tool call and is answered in the browser's agent surface
(`ToolCatalog.swift:512`). browse's `handoff` blocks the *script*, but:

- It is **anchored to a tab and to targets**: the registry resolves only on an exact
  `(handoffId, tabId, targetId, targetSessionId)` match (`session-manager/handoff.ts`).
  A re-attach rebinds it to the new target id; a detached target, a crashed tab, or a
  stopped session **cancels** it (`HandoffCancellationReason = "target-detached" |
  "target-crashed" | "session-stopped"`) rather than leaving the agent waiting out a
  timeout.
- It **registers before the human-only action is attempted**, with a held start
  (`HandoffWait.cancel`, "Defer human completion"), so there is no window in which the
  person acts and the agent is not listening.
- It **stops the script's own deadline while a person thinks.** `pauseExecutionTimeout`
  is the detail a naive implementation gets wrong: the timeout measures the *agent*, not
  the person. Ten minutes is the default hand-off budget (`page-recovery.ts:18`).
- It **tells the person where they are.** The card shows the origin
  (`page-status.ts:166-170`), the agent's message, and a "Your turn" header; it is
  suppressed on recorded tabs, where a system notification carries the same information
  and clicking it focuses the tab — a user gesture, so focus stealing is allowed there.
- It **cannot be faked by the page**: closed shadow root on an anonymous host, forced
  into the top layer, re-raised by a `MutationObserver` when the page removes or
  restyles it, rate-limited re-topping (10/s) so a page cannot fight it in a loop, and
  completion gated on `event.isTrusted` (`page-status.ts:247-258`).
- It **does not fight the thing the person is actually using.** The blue viewport edge
  is drawn outside the top layer specifically so a password manager's own popover stays
  on top and uncovered during the hand-off (`page-status.ts:11-14`).

And the toolbar button has a **priority order that always does something**: complete the
pending hand-off, else stop the running script, else toggle attachment. That single
ordering is why "the button is confusing" never became a bug class for them.

**What crab should take:** a `handoff`-shaped tool distinct from `ask_user`:
blocking, scoped to one tab, requiring the person to *act in the page* and then confirm,
with (a) deadline paused while pending, (b) cancellation on tab close / session stop
rather than timeout, (c) an in-surface confirmation control anchored to the tab showing
its origin, and (d) a stated priority for whatever single affordance the person clicks.
Crab's in-app surface means (c) can use AppKit rather than a shadow-root war with a page
— but the *shape* (tab anchor, pause, cancel, origin shown, trusted click only) is the
transferable part.

### 2.3 An allowlist that knows whose tab it is policing

browse enforces per-session domain allowlists on *observed* navigation, not just on
commanded navigation (`session-manager/navigation-guard.ts:1-20`): `Page.navigate` and
`Target.createTarget` are refused before they reach the browser; links, redirects,
`location` changes, form posts and popups are caught on main-frame CDP events, stopped
(`Page.stopLoading`) or replaced with `about:blank` if they commit, and a popup on a
disallowed host is closed. DNS rebinding is closed by resolving the host and refusing a
document whose **actual remote IP** is private when no allowlist entry names its host
exactly. And the honest limitation is in the same comment:

> Subresource requests (images, fetch, XHR, iframes, workers) are not blocked: CDP request
> interception (Fetch) is shared with Playwright's `page.route()` on the same debugger
> session, so the relay can't own it reliably.

Two things here crab does not have at all (verified: no origin allowlist in
`Sources/`, only the HTTP `Host`/`Origin` allowlist in `LoopbackHTTPServer.swift`), and
one thing it has better:

- **The allowlist is per session and opt-in.** A session with no allowlist is the
  current crab behaviour; a session created with one gets every navigation checked.
- **Enforcement is different for lent and owned tabs** (`navigation-guard.ts:137`): a
  lent tab is only policed *while the session is executing*, so the person's own
  browsing in that tab stays theirs. That one line is a policy crab's grant model has no
  equivalent for, and it is the right policy — the person should not be confined by an
  allowlist they gave an agent.
- **Crab is stronger on focus.** browse's guardrail refuses `Page.bringToFront` with a
  helpful message (`cdp/guardrails.ts:308`) — but that is one CDP method, and the
  extension-side default is only a default (§3). Crab's `scripts/check-no-ambush.sh`
  fails the build on any focus/activate path in agent-reachable code, with a baseline
  file. That is a stricter and more durable gate.

**Take:** opt-in `allowedOrigins` on the session grant; check on command, on observed
main-frame navigation, and on popup; resolve before allowing (rebinding); refuse
private/link-local unless named exactly; and state the subresource limitation in
`AGENT-SURFACE.md` rather than letting a caller assume containment. Crab can do better
than browse on the last point because it owns the network stack — but only after
measuring what CEF exposes; do not claim it before then.

### 2.4 A journal of what the agent did, redacted at write time

`session-manager/journal.ts`: one JSON line per execute call at
`<state>/sessions/<id>/journal.jsonl`, directories `0700`, files `0600`, pruned 14 days
after a session ends. It holds the agent's **code**, a result preview, start/end URL,
navigations, warnings, diagnostic — i.e. the trajectory crab's audit log deliberately
does not keep (crab keeps a digest, `AuditLog.digest`, which is client-reproducible and
reveals nothing).

The redaction is the interesting part, and it carries a war story:

> The identifier text around a credential word is bounded: an unbounded `[\w$-]*` before
> the word backtracks over every word character after each start position, so a long run
> of them (a 5 MB result, a base64 screenshot) made redaction quadratic and hung the
> relay.

Bounded affixes (`{0,64}`), plus explicit patterns for JWTs, `Bearer`/`Basic`, and known
key prefixes (`sk-`, `ghp_`, `AKIA`, `xox[bprs]`). Their performance test
(`cli/test/session-journal.test.ts`, "perf on huge results") exists *because* they shipped
that bug.

crab's situation: digest-only means an audit row proves *that* a call happened and with
which arguments, and nothing else. There is no way to answer "what did this session
actually do on Thursday" beyond replaying events, and no trajectory format for an eval
harness (`.plan/agent-benchmark.md` §3.2 identified this hole without knowing browse
filled it).

**Take:** a per-session, append-only JSONL on the same contract — 0700/0600, redact at
write, size-bound each field (browse uses 2000/400/240 chars), prune on a schedule, and
a *bounded* redaction regex with a large-input performance test from day one. Keep the
digest audit log beside it: the digest is the tamper-evident index; the journal is the
readable record.

### 2.5 Aftermath and agent-facing failure prose (smaller, cheap, high value)

Two mechanisms, both cheap for crab because the surface already carries a `hint`:

- **Challenge classification** (`execute/challenge-detection.ts`). Three outcomes, not
  one: `non-interactive` (Cloudflare "Just a moment…", Akamai and AWS WAF silent
  challenges, DataDome device check) → *wait, bounded*; `interactive` (Turnstile,
  reCAPTCHA/hCaptcha checkbox, PerimeterX "Press & Hold") → *never touch, report blocked,
  recommend handoff*; `block` (Cloudflare "Sorry, you have been blocked", Imperva "Access
  Denied") → *stop, retrying makes it worse*. Vendor markers plus title/text phrases,
  and generic phrases only count on short pages so an article about CAPTCHAs is not one.
  Their own trade-off sentence is worth copying into our design note: "a miss costs an
  agent turn, a false positive costs a 15 s wait or a needless handoff."
- **A catalogue of known-breakage prose** (`execute/page-recovery.ts`). Each entry names
  the cause, the consequence, and the recovery, e.g.:

  > `protectedExtensionUiWarning` — "Chromium blocked protected extension UI, possibly a
  > password manager. Ask the user to finish or dismiss it in the browser, then retry."

  > `defaultPageReattachedWarning` — "Chrome re-attached the debugger … which closes the
  > page object; `page` refers to the same tab again. **References to the old page in
  > state are stale.**"

crab's hints are one-liners that say what to do next (`AgentSurfaceHost.swift:105`,
`:3528-3541`) and they are good. What they never say is **what the agent just lost** —
"your tab id `tb_…` is gone", "your selector is stale because the document changed",
"this read was truncated at N bytes". browse made that a rule because a Playwright
handle silently rots; crab's handles rot too (reload, navigation, tab close) and today
the agent discovers it on the next call.

**Take:** (a) a `challenge` field in the page-read aftermath with the three-way kind and
a recommended action; (b) an audit of crab's `hint` strings for the
"what-you-lost" half, not just the "what-to-do" half. (b) is a one-afternoon change with
a measurable effect on agent retry behaviour, and it is exactly the kind of thing the
eval harness in `.plan/agent-benchmark.md` can score.

---

## 3. What browse does *not* enforce, and crab does

This section exists because the README is the most quotable artefact in the repo, and
the code does not always agree with it. Verified against source, not the README:

| Claim | Reality |
|---|---|
| "Agents can't switch you to their tabs or bring a window to the front" | **Default, not rule.** New tabs default `active:false` and windows `focused:false`, but `tabs.create` forwards the relay's `active` flag verbatim (`src/background/agent-relay/commands.ts:126`) and nothing re-checks the foreground afterwards. `groups.ts:7` even assumes an agent can focus a tab. |
| "Agents can't close a tab you lent them" | True of the extension's own paths (`cleanup()`, `ungroup()` never touch untracked tabs), but the relay's `tabs.remove` is a bare `chrome.tabs.remove(tabId)` with no ownership check (`commands.ts:142-144`). Relay policy again. |
| "Only a real click … finishes a handoff" | True for the card (`event.isTrusted` + closed root), and true for the toolbar *except* in `OPENCODE_BROWSER_TEST_HOOKS=1` builds, which expose `__opencodeBrowserTest.toolbarClick`. Also: the background forwards any `handoff.complete` whose `handoffId` is a string without checking it matches the outstanding one (`agent-relay.ts:501-507`). |
| `session_adopt` | Has no representation in the extension protocol at all. Adoption is relay-side; the extension only reports `toolbar.clicked` and displays `owner`. |
| Separate window "on another display when there's no room" | Emergent: no display enumeration; Chrome's own "must be half on a screen" refusal is used as the fallback walk. |

**Crab is already the stricter project here**, and this is worth stating plainly in
`AGENT-SURFACE.md` rather than leaving as folklore: `check-no-ambush.sh` is a build gate
over the whole codebase, not one CDP method plus a default. The lesson is not
"copy their safety" — it is **do not let a README sentence become the safety argument**.
Every crab claim of this form should name the gate that fails when it is violated.

---

## 4. What their testing says about ours

This is the part that changes `.plan/agent-benchmark.md`.

- **They do not measure agent task success either.** ~480 test cases, four distinct
  fakes (a `chrome.*` stub with a `Proxy` for the rest, a `FakeExtension` that is a real
  WebSocket client to a real relay with scripted CDP replies, a `ScriptedRelay` built
  from the relay's *own* pairing functions, and a hand-rolled DOM for the card), five
  real-browser harnesses, and 50 "scenarios" that are fixed code strings with exact
  assertions. No LLM, no goal, no completion judgement. Same gap as crab, reached from
  the opposite direction — which strengthens the case that the eval plan is not
  redundant work but the missing tier.
- **Their only CI browser test is allowed to fail.** The `browser` job in
  `.github/workflows/ci.yml` is `continue-on-error: true` and named "optional"; it runs
  exactly one harness (`execute-realm-browser.ts`). Everything else that touches
  Chromium + extension + relay runs manually on a disposable VM. The most valuable test
  is the one nobody is forced to keep green — the same failure mode crab risks with 19
  manual smokes against a CI that only runs `check.sh`. **`.plan/agent-benchmark.md` §10
  already keeps the eval out of `check.sh`; add a separate, blocking, slow job instead of
  an optional one.**
- **The seam is the same trick crab already uses.** `cli/test/support/browser-scene.ts`:
  temp home, port-patched built extension, a one-time pairing code written into the
  folder, `launchPersistentContext` with `--load-extension`, wait for
  `/extension/status` → `connected: true`. That is browse's `CRAB_SUPPORT_DIR`
  equivalent, and it confirms the eval plan's launch design is the natural shape rather
  than a compromise.
- **`stress/` is reliability measurement, not capability measurement** — and it is the
  thing crab has no ancestor for beyond `capacity-smoke.sh`. Their pass criteria are
  literal: calm success ≥ 0.9, every injected fault recovered ≤ 120 s (kill -9 the
  relay, freeze Chrome, drop the network, reload the extension), no stuck workers, no
  crash loops, bounded RSS < 50 MB/h, fds < 50/h, tabs < 10/h, no leaked tabs, every
  session tab tracked for idle cleanup. **That list is a ready-made `capacity-smoke.sh`
  spec for crab**, and none of it needs a model.

So: three tiers, not one. Deterministic corpus (capability), blocking-real-browser
(plumbing honesty), and soak-with-chaos (stability). The eval plan covers the first; it
should explicitly *not* try to cover the third.

---

## 5. What not to take

- **The tab-group choreography.** Twelve hundred lines of `tabGroups.move`,
  collapse-unless-active, zero-width title markers for group identity, and a popup
  adoption hook exist because browse lives inside Chrome's tab strip and must fight it
  for attention. Crab owns its window; "keep the agent's tabs out of the way" is a layout
  decision, not a race against another vendor's UI. Read `groups.ts` for the *rules*
  (collapsed by default, never move a tab under the person, restore collapsed state on
  restart, expand only while a hand-off waits) and implement none of the mechanics.
- **The relay/extension trust split.** Two processes, an ECDH pairing handshake, per-port
  HMAC proofs, and a set of promises that are only true because both halves agree. Crab
  is one process; its safety can be a `PolicyEngine` decision, not a protocol.
- **`execute` + the sandbox.** 790 lines of `execute-realm.ts` plus 391 of
  `file-roots.ts` plus a 2 s TerminateExecution slice — all of it purchased by exposing a
  language to the model. Their own comment is the argument against importing it: "this
  is defence in depth, not a security boundary as strong as a separate process."
- **`network-capture` + HAR redaction as a product surface.** Interesting (a
  `SecretCollector` with reusable `BC_SECRET_N` slots, retired refs that redact but never
  persist, one-time field patterns that record nothing reusable) but it is a large
  subsystem solving a problem crab has not been asked to solve. Mine the *pattern* —
  redaction refs that are stable across a capture — if crab ever ships capture.

---

## 6. Tickets

Ordered by value over cost. None of these is a rewrite; all of them are state crab
already has, recorded one more way.

**Filed as:** #8 tab provenance (also covers P0-4, the cleanup exemptions) · #9 hand-off
wait · #11 hand-off surface and priority order · #10 person interaction action shape ·
\\#12 origin allowlist · #13 journal · #14 challenge outcome · #15 failure prose ·
\\#16 blocking real-browser CI · #17 soak criteria.

### P0 — provenance and the hand-off wait

1. **`TabProvenance` on the tab model** — `agentOpened(sessionID)` vs `lentByPerson`,
   set at creation, never inferred later. Pin/move-out-of-agent-space clears it to the
   person's. Gate every destructive path (close, cleanup, navigate, group) on it.
   *Evidence: `tab-cleanup.ts:4-8`, `grouping.ts:159-178`.*
2. **`handoff` tool distinct from `ask_user`** — tab-scoped, blocking, registers before
   the action, pauses the tool deadline while pending, cancels on tab close / session
   stop / target change, returns `{outcome: resolved | cancelled(reason) | timed_out}`.
   *Evidence: `session-manager/handoff.ts`, `execution.ts` (`pauseExecutionTimeout`),
   `page-recovery.ts:18`.*
3. **A single priority order for the person's one affordance** — complete a pending
   hand-off, else stop, else toggle. Document it; test it. *Evidence: toolbar priority
   in `relay/tab-presentation.ts`.*
4. **Cleanup exemptions stated as a rule** — never while running, awaiting the person, or
   recording. Not "after N minutes" alone. *Evidence: `agent-relay.ts:426`.*

### P1 — allowlist and journal

5. **Opt-in `allowedOrigins` on `SessionGrant`** — checked on command, on observed
   main-frame navigation and popup; resolve-before-allow; private/link-local refused
   unless named exactly; **lent tabs policed only while executing**. State the
   subresource limitation or measure it. *Evidence: `navigation-guard.ts`, `origins.ts`,
   `cdp/guardrails.ts`.*
6. **Per-session journal** — JSONL, 0700/0600, redact-at-write with bounded regexes,
   field caps, 14-day prune, plus a large-input performance test. Keep `AuditLog.digest`
   as the index. *Evidence: `session-manager/journal.ts`.*

### P2 — failure prose and aftermath

7. **`challenge` aftermath field** — three kinds (`non-interactive` / `interactive` /
   `block`) with a recommended action, conservative detection, and the
   "miss vs false positive" trade-off written down. *Evidence:
   `execute/challenge-detection.ts`.*
8. **Audit every `hint` for the "what you lost" half.** Tab id gone, selector stale,
   read truncated, dialog dismissed. *Evidence: `execute/page-recovery.ts`.*

### P3 — earned by the eval, not before

9. **A blocking real-browser job in CI.** Not `continue-on-error`. Separate workflow,
   longer timeout, runs the plumbing harness plus the deterministic corpus. *Evidence:
   `.github/workflows/ci.yml` `browser` job.*
10. **A soak spec for `capacity-smoke.sh`** — success rate, fault recovery bound, RSS/fd/
    tab growth, leaked tabs, untracked tabs. Copy their criteria list verbatim and adjust
    thresholds after a first run. *Evidence: `stress/soak.ts`.*

### P4 — person-facing evidence (not agent tools)

11. **Flight recorder** — a person-only rolling buffer (30–60 s) per tab, saved on demand or on
    failure. No agent tool starts, stops or reads it, exactly like the terminal panel; a visible
    indicator while recording, auto-expiry, and the same at-rest protection as history. This is
    the one item in browse's recording list that answers "what did the agent actually do" without
    opening a new read capability.
12. **Redacted request index, only if a real failure needs it** — method, host, path with the query
    stripped, status class, duration, bytes. No headers, no bodies, no cookies and no HAR. A
    denylist redaction of a full HAR is a new exfiltration surface; an allowlist index is not.
    CDP already serves anyone who needs a real HAR, outside the audited surface.

*(P4 items are not yet filed as issues.)*

---

## 7. Changes to `.plan/agent-benchmark.md`

- §3.1 said "there is no approval path, so the corpus must not need one". **P0-2
  changes that premise.** If `handoff` lands, add a hand-off case class (login, 2FA,
  payment confirmation) and a metric for "agent correctly waited / incorrectly proceeded
  / gave up". Until then the constraint stands.
- §3.2 said the trajectory must be recorded by the harness "because the product does not".
  A product journal (P1-6) makes the harness a *reader*, not a recorder — better, and it
  means the eval can run against a real session with no special build.
- §10 kept the eval out of `check.sh`. Keep that, and add P3-9: a *blocking* slow job,
  because browsing's one browser job being optional is a cautionary tale, not a model.

---

## 8. Open questions for the person

1. **Is `handoff` a tool or a mode of `ask_user`?** A separate verb is clearer to a model
   and to `PolicyEngine`, but adds a 59th tool and a second confirmation surface. My
   read: separate, because the semantics differ (act-then-confirm vs answer-a-question)
   and `ask:user` already covers both without widening.
2. **Does the journal belong in the audit log or beside it?** Beside it, on their
   reasoning: the digest is tamper-evident by construction, the journal is redacted prose
   and cannot be. Merging them would let a redaction bug eat audit evidence.
3. **Do we want an origin allowlist at all?** It is the largest new safety surface in
   this list, and crab's grant model already bounds *whose* tabs a session may touch.
   Allowlist bounds *where* those tabs may go — a different axis, and only worth building
   if someone will actually set it. If the answer is "no one will", take P1-6 first.
4. **Now that provenance is explicit, is `act:tabs(own)` still the right capability
   boundary?** It currently means "tabs in this session's space". With provenance it could
   mean two capabilities — act on agent-opened tabs, act on lent tabs — which would let a
   person lend a tab read-only. That is a grant-model change and should not ride along
   with this work.

---

## 9. Recording and network capture — the line

A second pass over browse's `network`, `recording` and `flight_recorder` tools, with crab's
boundary in mind. This refines §5's refusal of network capture; it does not reverse it.

**Take the flight recorder, person-facing.** Last 30–60 seconds per tab, saved on demand or
when something breaks. It turns `agent_action_completed` and the audit log into something a
person can watch, and it answers the question a support report cannot: "the click did
nothing — what did it actually do?" Make it person-only exactly like the terminal panel: no
agent tool starts, stops or reads it, the buffer is not on the agent surface, a visible
indicator runs while recording, and it expires on a schedule. A recording of an authenticated
page is the most sensitive artifact the browser can write, so it gets the same at-rest
protection as history and never includes the hand-off card or the agent cursor unless asked.

**Do not put recording on the agent surface.** Browse exposes `recording` to the agent. For
crab that would make the agent a producer of the person's evidence, which is the wrong
direction: evidence the agent can shape is not evidence.

**Do not ship HAR, redacted or otherwise.** A HAR is a debugging archive of request and
response headers, cookies, bodies, timings and redirect chains. Redaction is a denylist, and
a HAR has too many places for it to miss: credentials in query strings, `Referer`,
`Set-Cookie`, `Authorization`, JSON bodies, custom `_headers`, and WebSocket frames the format
does not represent at all. More importantly, it is a new read capability that bypasses the
page boundary: today an agent reads what the page renders; a HAR tool reads what the page
*sent*, whether or not the page showed it. That needs its own capability, provenance tag,
audit rows and person grant — a large hole for a debugging convenience. CDP opt-in already
serves the power user, and that path is explicitly outside the audited surface
(`capabilities.unmediated_devtools`).

**If network observability is earned, ship a request index.** Method, host, path with the
query stripped, status class, duration, byte count. Allowlist-shaped, not denylist-shaped.
No headers, no bodies, no cookies. It is testable, bounded, and cannot leak a token through a
field nobody remembered to redact.

**For the eval, the fixture's server log is the oracle.** A HAR tool would buy the
deterministic tier nothing: the loopback fixture already records the request the click sent,
and that oracle does not depend on the tool under test. If the corpus ever needs a network
assertion, add it to the fixture, not to the MCP surface.

Priority: flight recorder → request index (only on demand) → a session-trace JSON built from
the existing event stream, journal and change diffs → never HAR → never always-on recording.
