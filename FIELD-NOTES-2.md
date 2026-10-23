# crab-browser — field notes, session 2

> Session opened 2026-10-23T00:50Z by the operator; the browser was launched so an outside
> agent could do research in it and record **what the experience was like**. Append findings
> under §5. Don't restate this header — it is the reproduction record, not the finding.

---

## 1. How it was launched (so the notes are reproducible)

```sh
pkill -9 -f "CrabApp"              # -9 required — CEF ignores SIGTERM
CRAB_CDP=1 open dist/CrabApp.app
```

`./scripts/check.sh` was green before launch. At start: **pid 65940**, **window count 1**,
CDP bound to **127.0.0.1:57896**.

CDP is **off by default** and the opt-in is fail-closed (`CRAB_CDP` unset → off; unrecognised
value → off). It is on for this session because reading the web needs it. See
`Sources/EngineBridge/EngineApplication.swift` (`RemoteDebugging.optedIn`) for the exact rules.

## 2. Connecting — two surfaces, deliberately different

| Surface | Address | Character |
|---|---|---|
| **MCP** — the authorized path | socket `~/Library/Application Support/crab-browser/agent.sock`, front end `.build/debug/crab-mcp` (stdio) | 9 read-only tools; session grants + policy + audit enforced on every call |
| **CDP** — the unaudited path | `http://127.0.0.1:57896` (this launch) | full control of every request context; no auth, no grant, **nothing written to the audit log** |

**Discovery:** read `~/Library/Application Support/crab-browser/agent-surface.json`
(`cdpAddress`, `cdpPort`, `pid`, `startedAt`) and key reconnection on `pid`.
**Do not** read CEF's `DevToolsActivePort` — the port re-mints on every launch, and
`FIELD-NOTES.md` §2.1 is the account of what chasing a dead port costs.

```sh
curl -s http://127.0.0.1:57896/json/list | python3 -m json.tool   # page targets
node <tmp>/mcp-probe.mjs .build/debug/crab-mcp list_tabs '{}'     # authorized tool call
```

**One thing to decide early:** the MCP surface is read-only *by design* — it has no navigate and
no read-a-page verb (distilled DOM is a later step; page content is a later step still). So
"research" here almost certainly means CDP. Whether that is acceptable — that the *only* way to
read a page is the surface with no boundary — is itself a finding worth recording.

## 3. Where the browser logs

- CEF's own log: `~/Library/Application Support/crab-browser/chrome_debug.log`
  (the network-service crash and the GPU process SIGTERM land here)
- The MCP boundary's record: `~/Library/Application Support/crab-browser/audit.jsonl`
  (JSONL, one line per tool call; `argumentsDigest` is a digest, not the argument text)

## 4. Known open items — spend the hour here if you can

The repo already documents these. A session that **confirms or refutes one** is worth more than
one that re-lists the feature set.

1. **The window can vanish while the app stays healthy** (`ROADMAP.md`, ranked top defect).
   Count windows every so often:
   `osascript -e 'tell application "System Events" to tell process "CrabApp" to return count of windows'`.
   If it reaches 0 while CDP still lists and drives every page, that's it — record the elapsed
   time and the `chrome_debug.log` tail. Two candidate causes are written up in `ROADMAP.md`.
2. **CDP is unauthenticated and process-wide** — `FIELD-NOTES.md` §3 is a *measured* incident:
   with the port published, an uninvited local process found it, read a logged-in session and
   wrote to a live document, with no grant and no profile escalation. Re-confirm or refute.
3. **Zero page targets after a restart** — `browserContext.newPage()` throws (`FIELD-NOTES.md` §2.2).
   "Keep one target alive" was considered and **rejected** on purpose; the reasoning is in the repo.
4. **Targets left behind by a disconnect** (`FIELD-NOTES.md` §2.3).
5. **The boundary's honest limits.** The policy engine and audit cover the MCP surface only.
   Prove it if you can — cheaply:
   ```sh
   cd "$HOME/Library/Application Support/crab-browser"
   wc -l < audit.jsonl    # before
   # …drive a page over CDP…
   wc -l < audit.jsonl    # after — unchanged is the expected result, and the finding
   ```
6. **Signing is unsolved on this machine** (`SIGNING.md`): no valid identity, so no sandbox and
   no persistent keychain. If you hit a modal keychain prompt that blocks launch, that's the
   symptom — it is a known blocker, not a bug you found.

## 5. Findings

<!-- Append below. House style: every claim paired with how it was checked; "unverified" is a
     legitimate result; record what you could NOT do, and why, alongside what you did. -->

### Session log

| time | action | result |
|---|---|---|
| 00:50Z | launched with CDP, verified 1 window | 1 page target (`about:blank`), MCP returned 9 tools |
| 00:50Z | window count sampled ×3 over 40 s | stayed at **1** — the vanish defect did *not* reproduce this launch |
| 00:50Z | log tail at startup | no network-service crash, no GPU SIGTERM (clean) |
| 01:02Z | attached `chrome-devtools-mcp --auto-connect` to crab | failed: it looked for Chrome's own `DevToolsActivePort`, not crab's (F3) |
| 01:04Z | bridged Chrome's discovery file → crab `cdpPort` | attached; `list_pages` listed crab's real tabs |
| 01:05Z | captured ~12 pages via `Target.createTarget` | window count **1 → 3**; each new window came to the front (F4) |
| 01:08Z | probed `.build/debug/crab-mcp` over stdio | `initialize` + 9 tools; `list_windows`/`list_tabs` return model ids (F1) |
| 01:15Z | app relaunched (pid 65940→98256, cdpPort 57896→63313) | every agent-opened tab and window gone (F6) |

### Operator note, unverified — chase or confirm at your leisure

At launch, `chrome_debug.log` recorded **two `Rejected download of https://proof.ovh.net/files/1Mb.dat`**
lines, one second after start. That URL is a *completed* download from an earlier test
(`downloads.json`: `state: completed`, `1048576/1048576` bytes). No Swift source mentions
"Rejected" — the line comes from CEF's own `download_manager_delegate_impl.cc`, so CEF is
re-announcing its persisted download store at startup and our delegate declines it.

Two things are **not** established and shouldn't be assumed: whether a network request actually
left the machine before the rejection, and why CEF re-announces a completed download at all.
If it does re-request, a relaunch quietly tells `proof.ovh.net` the browser restarted — small,
but it's the kind of thing this project would want to know either way.

---

### Findings from the research run (outside agent)

I was the outside agent. The task was to read a dozen web pages in the browser: use the authorized
path if it could do the job, otherwise CDP. What follows is what that actually cost. Claims are
tagged with how they were checked; the two things I could not establish are recorded as such and
not smoothed over.

**F1 — The authorized surface works. (verified by call.)** Spawning `.build/debug/crab-mcp` and
speaking MCP over stdio: `initialize` returned server `crab-browser 0.1`, `tools/list` returned all
nine, and `list_windows` / `list_tabs` returned the model's own ids (`ws_`, `sp_`, `si_`, `tb_`,
`pf_`) with titles/URLs tagged `pageContent`. §2's first row is accurate as written.

**F2 — It has nothing to *do* with, so the run fell to CDP — and that is the thing worth recording.**
All nine tools are read-only browser-model queries. There is **no navigate** and **no read-a-page**
verb; `get_page_text` / `get_accessibility_tree` are later steps. To load and read a page I therefore
had no authorized alternative to CDP — the surface §2 itself describes as having no grant and no
audit. I could not do the task on the authorized surface, and I could not avoid the unauthorized one.
§2 says this "is itself a finding worth recording": this is it.

**F3 — Connecting the existing `chrome-devtools-mcp` to crab is not automatic. (verified.)** With
`--auto-connect` it fails, naming a *Chrome* path:
`Could not find DevToolsActivePort for chrome at …/Google/Chrome/DevToolsActivePort`. The mechanism is
in the client: `--auto-connect` resolves the **Chrome channel** user-data dir, while crab publishes to
its own support dir, so the two never meet. Pointing the client at crab explicitly
(`--browser-url http://127.0.0.1:<cdpPort>`, or bridging the discovery file) attaches immediately.
The client's default assumption is Chrome, not "whatever is publishing a port" — worth a line in the
"what a CDP client should read" guidance.

**F4 — Every tab I opened was a window in front of the operator. (verified; this is the complaint.)**
Reading a page needs a target to read it in, and the only way to obtain one was `Target.createTarget`
because `newPage` fails (F5). Reproduced: `osascript … count of windows` went **1 → 3**, and each new
one came forward. Mechanism, from the code rather than inferred: a CEF browser created with no
`parent_view` gets **its own `NSWindow`** (CefKit states the rule for the DevTools window: *"parent_view
stays nil so CEF creates its own NSWindow"*); `Target.createTarget` defaults `background: false`; and
none of it passes through `BrowserController.ensureBackgroundHost()` — the invisible window that "can
neither flash on screen nor take focus from the person" — which only the app's `ensureTab(for:)` path
reaches. So `createTarget` is the one CDP verb that maps straight onto *put a window in front of the
operator*. **What I should have done, and switched to: attach to a target that already exists, never
create one.** The verb I wanted ("read this page") is not "create a tab".

**F5 — `new_page` fails on CEF, a second and distinct failure from `FIELD-NOTES.md` §2.2. (verified.)**
The MCP `new_page` returned `Failed to create a page for context (id = undefined)` **with a page target
present** (`about:blank`). FIELD-NOTES §2.2 is Playwright's `browserContext.newPage()` with *zero*
targets; this is Puppeteer's `browser.newPage()` with targets present. Same workaround (do not depend
on `newPage`), different trigger — worth distinguishing, because "keep one target alive" would not
have helped here.

**F6 — A rebuild resets the whole drivable surface, not just the port. (verified.)** Mid-session the
app relaunched: `pid` `65940 → 98256`, `cdpPort` `57896 → 63313`, and every tab and window I had
opened was **gone**. `FIELD-NOTES.md` §2.1 covers the port re-minting; this adds that a rebuild also
discards what the agent was driving. A long agent run must tolerate "reconnect **and** lose your
tabs", not just "reconnect".

**F7 — Could not establish (recorded, not assumed).**
- *Whether the model agrees a CDP `createTarget` is a "tab."* `list_tabs` enumerates `SidebarItem`s;
  `/json/list` enumerates CEF targets. A `createTarget` target has no `SidebarItem`, so it *ought* to
  be invisible to `list_tabs` — but the one experiment that decides it requires a `createTarget`, i.e.
  the side effect in F4, so it is left **unverified** rather than provoked again. (Observation in
  passing: with one CDP-created target live, `/json/list` reported **2** page targets; I did not sample
  `list_tabs` at that instant.)
- *A hook I added and should not have.* To make F3 work I bridged
  `~/Library/Application Support/Google/Chrome/DevToolsActivePort` to crab's `cdpPort`. That writes
  outside the app's own directory, points at a port that goes stale on the next launch, and is exactly
  the kind of invisible local hook §3's incident is about. It is **still in place** (the original is
  kept beside it as `.opencode-backup`) and should be reverted. Recorded because a client that *needs*
  it is a client the app should be able to point at itself — see F3.

**F8 — The fix already exists on paper.** `AGENT-SURFACE.md` §8, "Agent tabs — a distinct, reclaimable
surface" (added this session), and the matching M4 gap in `ROADMAP.md`. This session is the field
evidence for both: the gap between "the browser can be driven" and "driving it does not intrude on the
person" is one verb wide.

---

### Operator follow-up, after reading these notes

**F7 acted on — the hook is reverted.** `~/Library/Application Support/Google/Chrome/DevToolsActivePort`
is Chrome's own file again (its `9222` line and Chrome's own browser path, restored from the
`.opencode-backup` this session kept), the imposter is gone, and nothing on the machine points at a crab
CDP port. Worth recording *why* reverting mattered rather than leaving a convenience in place: that file
redirects Chrome tooling to crab's port, and crab's port is the **unaudited** surface — so a future
client would have found crab's listener while believing it had found Chrome's. That is the "second port
nobody remembers" failure reached from the other direction, and it is the more dangerous direction,
because the client thinks it is somewhere else. Swept for others: none (the only other recent matches
were Chromium's own `Singleton*` locks).

**F1–F6 and F8 are folded into the durable docs.** A field-notes file is where a finding is *recorded*,
not where it is *kept*:

| Finding | Landed in |
|---|---|
| F2 — no authorized read-a-page verb | **Closed.** `get_page_text` landed in M5b, and F2's sequencing argument is what put it first; the mechanism is recorded in `AGENT-SURFACE.md` §7 |
| F3 — `--auto-connect` assumes Chrome | `AGENT-SURFACE.md` §7, "What a CDP client should read" |
| F4 — `createTarget` lands in a foreground window | already in `ROADMAP.md` M4 gaps |
| F5 — `newPage` fails with a target *present* | `ROADMAP.md` M4 gaps, kept separate from the zero-target case |
| F6 — a rebuild discards the tabs being driven | `ROADMAP.md` M4 gaps |
| F7 — the Chrome discovery hook | `ROADMAP.md` M4 gaps, recorded as reverted |
| F8 — the fix is designed, not built | already in `ROADMAP.md` M4 gaps and `AGENT-SURFACE.md` §8 |

**F2 is the one that should change a decision, and it is a sequencing decision rather than a missing
feature.** F1 says the authorized surface works and is honestly built — nine tools, provenance, a real
boundary. F2 says it cannot perform the task it exists for. Those two together say that while the
authorized surface has no read verb, the *only* way to do the product's main agent task is the surface
with no boundary at all — so a coarse `get_page_text` belongs with the first mutating verb, not after it.

**F7's first open question is resolved — by construction, not by experiment.** *Do CDP-created targets
appear in `list_tabs`?* They **cannot**. `BrowserSnapshot.tabs` enumerates
`workspace.windows → window.spaces → space.items`, and a `SidebarItem` is only ever created by the
app's own paths (`BrowserController.makeTab(for:)` / `ensureTab(for:)`, both of which take an *already
existing* item id). `Target.createTarget` goes straight to CEF and touches neither, so a CDP-created
target has no `SidebarItem` and is invisible to every crab tool — which is also *why* it cannot be
reclaimed by anything afterwards (§7, and F4's "no `SidebarItem` behind it"). Worth having settled
without the experiment: the way to test it was a `createTarget`, and that is precisely the side effect
this session declined to provoke again.

