# crab-browser — field notes, session 3

**Date:** 2026-10-24 · **App:** `dist/CrabScape.app` — the session opened on a **stale running image**
and closed after **rebuilding and relaunching to verify it** (see F1 and F11)
· **Client:** `.build/debug/crab`, the developer front over the MCP socket · **Transport:** stdio
· **CDP: off** throughout (`agent-surface.json` → `cdpPort: 0`, `cdpAddress: ""`)

What the session actually did, so you can judge relevance: an outside agent drove a **real research
task** — reading roughly a dozen public pages (a think-tank report, the European Commission, GOV.UK,
PNAS/PMC, a Canadian federal report, a US case analysis) to write a lesson. It used **only the
authorized surface**, never CDP. Findings are tagged with how they were checked.

---

## 1. Why this session is different from sessions 1 and 2

Both earlier field notes were written from the **CDP** path, and session 2's headline finding (its
F2) was that the authorized surface was **unusable for the product's main task**: nine read-only
tools, no `navigate`, no read-a-page verb, so the only way to read a page was the surface with no
grant and no audit.

Session 3 used the **`crab` CLI** — the MCP socket, stdio (`feat(cli): add crab …`, HEAD
`2026-10-24 10:55:26`). That changes the answer to session 2's central complaint, and it changes
which surface's quirks are worth writing down. CDP was not touched and was not even enabled.

---

## 2. Findings

### F1 — The running app is older than the binary on disk, so every self-report below is stale. (verified; this is the finding that reframes the rest)

The most important thing measured this session is that **what was measured is not what is in the
tree.**

```
$ ps -o lstart= -p 12645
Fri 23 Oct 14:49:31 2026                     # the running process

$ stat -f "%Sm  %N" dist/CrabScape.app/Contents/MacOS/CrabApp
2026-10-23 17:37:17  …/CrabApp              # the file on disk — 2h48m LATER
```

The process was launched at **14:49:31**; the binary it was launched from was **replaced** at
**17:37:17** (the pattern `scripts/bundle.sh` produces — it `rm -rf`s the bundle and `mv`s a new one
in, which leaves a running process executing a deleted inode). Two independent checks agree that the
running image predates the working tree:

- The running image **does not contain** the string `may change the browser it is bound to`, which
  the current `BrowserSnapshot.capabilities` note is built from (`grep -c` → `0`).
- `capabilities` returns a payload shape the source no longer produces: it carries a **`milestone`
  field** and **no `capabilities` array**, while `CapabilitiesPayload` today has **no `milestone`**
  field and **does** have a `capabilities` array (`BrowserSnapshot.swift:1095`).

**The consequence is the point.** The running app reports

```json
{ "milestone": "M4", "read_only": true, "tool_count": 11, "server": "crab-browser", … }
```

while the *same session* was allowed to call `open_tab`, `navigate`, `close_tab` and `click`
(all `outcome: "allowed"` in `audit.jsonl`, all `transport: "stdio"`), and `crab tools` advertises
**21** verbs. The source says this exact contradiction was found and fixed — `read_only`, it says,
"was hardcoded `true` while the surface could act, which made this the one summary a caller reads
*into* a lie." **The fix is in the tree; the running app predates it.** So an agent that asks this
build "what may I do?" is told *read-only, 11 tools* and is then permitted to navigate the web.

**Verified — the repair was observed, not merely inferred.** After `./scripts/bundle.sh` and a
relaunch (F11), the same call returns a payload of the shape the source describes, and every stale
value corrects at once:

| | stale running image | after rebuild + relaunch |
|---|---|---|
| `milestone` field | `"M4"` | **absent** (as the source has it) |
| `read_only` | `true` | **`false`** |
| `tool_count` | `11` | **`22`** |
| `capabilities` array | **absent** | `["act:page","act:tabs(own)","read:page","read:sidebar"]` |
| `crab tools` | 21 names | 22 names |
| `type_text` | **absent** | **present** |

That last row also settles F10's `type_text` contradiction: the running image simply predated the
re-enable, so the verb was genuinely not served by *that* build. The mtime that "disagreed" was
`ToolCatalog.swift`'s, and the resolution is that the image running was older than *all* of the file
mtimes, not newer than some.

**What to do with this:** it is not a bug report, it is a *measurement validity* result. Sessions 1
and 2 recorded the port and pid so the notes were reproducible; this session adds that **pid is not
enough when the binary can be swapped underneath a live process**. Record the process start time
*and* the binary mtime, and compare them — if the binary is newer, the notes describe a build nobody
can run any more. The rule is one line and it is cheap:

```sh
ps -o lstart= -p <pid>                                    # must be NEWER than …
stat -f "%Sm" dist/CrabScape.app/Contents/MacOS/CrabApp   # … this, or you are measuring a ghost
```

At its worst this session the two were **2h48m** apart (see the block at the top of this finding).

### F2 — The authorized surface can now do the whole read-a-page loop. (verified by doing it)

Session 2's F2 — "no navigate and no read-a-page verb, so reading a page means CDP" — is **closed on
the CLI path.** The full loop ran end to end over stdio: `open_tab` → `wait_for_navigation` →
`get_page_text` → `get_distilled_dom` → `navigate` → `close_tab`, ~12 pages, no CDP.

Two details worth keeping:

- `get_distilled_dom` returns the page's `title`, `language`, `headings` and `links` bounded by
  `max_nodes` — enough to follow links by resolving `href` against the current page, which is how
  this session navigated without ever needing `click`.
- `get_page_text` reports `truncated` and a byte count, so "read more" is a bounded retry
  (`limit` up to 32768) rather than a guess. The 20000-byte default was enough for the think-tank
  report and too small for the case analysis; the flag told me which.

### F3 — Every CLI call is audited, including the acting ones. (verified by counting the log)

`~/Library/Application Support/crab-browser/audit.jsonl` grew from **364** to **379** lines across
this session, and my calls appear in it with `transport: "stdio"`:

```
2026-10-24T15:16:36.389Z stdio allowed open_tab
2026-10-24T15:16:44.781Z stdio allowed click
2026-10-24T15:17:06.780Z stdio allowed navigate
2026-10-24T15:18:49.103Z stdio allowed close_tab
```

This is the answer session 2 could not get. Its F2 rested on *"the only way to read a page is the
surface with no grant and no audit"*; on the CLI path there is now both a grant and an audit. Whole-log
shape for context: **364 lines at session start, `allowed` 344 / `failed` 20, `stdio` 343 / `http` 21**
— so the loopback HTTP transport is audited too (21 calls), and `failed` in this log means *the tool's
own answer was an error* (page read timed out, target did not exist), **not** a policy denial.

**The interesting case, tested — a denial is audited, under its own outcome.** `navigate` to a `file:`
URL is refused by design (`navigate:file` is deliberately outside every default grant), so one
deliberate denial settles it:

```
2026-10-24T18:59:13.849Z stdio denied navigate ['si_ac95f2c3-592b-4b1d-a3c8-70f03dffe0d1']
```

All three outcomes are therefore represented in the log — `allowed`, `failed` (*the tool's own answer
was an error*) and `denied` (*the boundary refused*) — and `denied` is distinguishable from `failed`.
That distinction is the one that matters for an agent reading its own record: "I asked for something I
may not do" is a different fact from "I asked for something that went wrong."

The refusal message is worth quoting for the same reason the outcome is: it names the missing
capability, explains why the capability the caller *declared* is not an authorization, and cites the
doc —

> Denied: navigate requires 'navigate:file', but the request declared 'act:tabs(own)'. A capability
> the caller chooses is not an authorization. This session does not hold 'navigate:file'. It has to be
> on the grant before the call is made (`AGENT-SURFACE.md` §6) — an approval granted after the fact is
> not an authorization.

That is what a refusal should look like: it tells the caller what to change, not merely that it failed.

### F4 — Two concurrent `crab exec` calls race, and one loses the connection. (reproduced on the stale build; **fixed and re-tested clean** — see below)

```
$ (crab exec list_tabs & crab exec list_tabs & wait)
call A: crab: could not talk to the browser: the browser closed the connection
call B: {"count": 4, "tabs": [ … ]}
```

Reproduced deliberately, 1-of-2 failing. It also happened organically three times earlier in the
session before I stopped parallelising. The message is misleading in a way that costs time —
**"the browser closed the connection"** reads like the app died, and the correct response is to
retry, not to go and check whether CrabApp is still up. It was: the sibling call in the same
invocation succeeded.

*Not established at the time:* whether the fault was the CLI opening a connection per call, the
server's "a fresh server per connection" design (`AgentSurfaceHost.swift:405`), or the socket
accepting one client at a time.

**Corrected — it was the socket, and it is fixed.** §5 records the fix: the CLI now retries the
one-client refusal (5 attempts, 100–500 ms backoff) and `crab help` says so outright — *"The browser
accepts one client at a time; concurrent calls are retried briefly."* I re-ran it on the current build
after reading §5, because my F11 had claimed F4 still reproduced **without my having tested that**:

```
$ for i in 1 2 3 4 5; do (crab exec list_tabs & crab exec list_tabs & wait); done
pair 1: A=[Titles, URLs and icon links are page-authored…] B=[Titles, URLs and icon links are page-authored…]
…
pair 5: A=[Titles, URLs and icon links are page-authored…] B=[Titles, URLs and icon links are page-authored…]
```

**Five concurrent pairs, ten calls, zero refusals.** So the original finding stands as a real defect
found on a stale build, and the retry closes it. The correction is recorded rather than the original
being quietly edited, because the mistake — *asserting a re-test I had not run* — is the same class of
error as F5's confound and worth being visible.

### F5 — `click` reported success while delivering nothing — and my first reading of *why* was confounded. (verified; corrected here and in §5)

The tool's summary says it is "**Refused** unless the tab is the selected tab of a pane in the
window's active space: CEF delivers input only to a displayed page." Observed twice, and the two
readings disagree:

| | stale build, app **not** frontmost | fresh build, app **frontmost** |
|---|---|---|
| `get_active_context` | my tab **is** the active tab | my tab **is** the active tab |
| `click` result | `"Clicked the element."` + point `(123, 1343.6)` | `"Clicked the element."` + point `(504.5, 722.7)` |
| `get_tab` after | `https://example.com/` — **unchanged** | `https://www.iana.org/help/example-domains` — **navigated** |

**Two variables changed between those runs, and I wrote the story from one of them.** I had just
rebuilt the app (F11) *and* the app happened to be frontmost, and I concluded "works when frontmost,
silently no-ops when not." The evidence does not support that. §5 names the actual cause: the stale
build carried a `notDisplayed`/`notFrontmost` gate that an agent's own tabs — which live in the
**offscreen host** — could never satisfy, and `3753e6e` removed it. The engineer then measured the
decisive case directly: app `frontmost=false`, tab offscreen, `click` → `clicked:1`, `type_text` →
`typed:hello`.

The corrected finding is narrower and sharper than my first version:

- **The gate was the bug, and it was an agent-tab bug, not a focus bug.** Writing it as "the app must
  be frontmost" would have sent a reader to fix the wrong thing, which is exactly the failure this
  kind of note exists to prevent.
- **What survives from the first reading** is the part about the *report*: in the stale build the verb
  answered `"Clicked the element."` and echoed a click point while the page did not move. A verb that
  reports an action that did not happen is the class `ToolCatalog.unimplemented` exists for — the same
  class `type_text` was in before it was repaired.
- **Also survives, and is a hazard on any build:** `eh_1`'s box was `x:82 y:1334` in one run and
  `x:463.5 y:732` in the other — same element, same page, because the box is viewport-relative. §5
  records that the box is now scrolled into view before measuring, so a below-the-fold handle no
  longer produces a point outside the view.

**The lesson, and it is the second time this session:** I changed two things and reported one cause.
F1 was the first instance (a stale build, read as a live behaviour); this is the second (a stale
build *and* window focus, read as focus). Both were caught only because the engineer re-measured
instead of accepting the note as written.

### F6 — `crab` is not on PATH, and no install step had been run on this machine. (verified)

`which crab` → not found. At the time, the binary was `.build/debug/crab` and `README.md:127`
documented it only by that relative path, while `scripts/` held `bundle.sh`, `check.sh`,
`check-engine-seam.sh` and `test-count.sh` — **no install target**, nothing mentioning `PATH`. So a
session arriving with the prompt's "`crab` is a client of its MCP surface" gets `command not found`
and has to find the repo first. The contrast is the point: the *app* bundle gets naming, icon,
re-signing and verification in `bundle.sh`, while the CLI — the developer and agent front door — had
no front-door step at all.

**Corrected — the step now exists; it simply has not been run here.** §5 records `scripts/install-cli.sh`,
which builds and symlinks `crab` and `crab-mcp` into `~/.local/bin` (or `CRAB_BIN_DIR`) and prints the
PATH line. Checked on this machine after reading §5:

```
$ ls ~/.local/bin/crab
ls: /Users/ladmin/.local/bin/crab: No such file or directory
```

So the finding is *fixed in the tree, not yet in effect on this machine* — worth distinguishing, since
a reader who takes §5's "Fixed" at face value would expect `crab` to resolve and it does not. Running
`./scripts/install-cli.sh` is the missing step.

### F7 — `open_tab` does **not** steal focus. Session 2's F4 does not reproduce here. (verified)

Session 2's F4 was the loud one: **"Every tab I opened was a window in front of the operator"** —
`Target.createTarget` landed in a foreground `NSWindow` because it bypassed
`BrowserController.ensureBackgroundHost()`. Measured this session, through the CLI:

```
before open_tab: count of windows = 1
after  open_tab: count of windows = 1
after  click:    count of windows = 1
```

Unchanged throughout a 12-page run. So F4 is a property of the **CDP verb**, not of the app: the
authorized `open_tab` goes through the app's own path and lands in the background host, exactly as
designed. **This is the good news of the session and it is worth stating plainly**, because session
2's complaint ("driving the browser intrudes on the person") does not hold on the path an agent
should be using. It also sharpens F8 of session 2: the fix it asked for (an agent tab surface) is
already how `open_tab` behaves; what was missing was an authorized way to *get* one.

### F8 — `close_tab` archives, does not delete. (verified)

Both closes this session returned **`"Archived, not deleted — this is undoable."`** Consistent with
the source's note that close is archive and therefore has an undo entry. Worth recording next to F7,
because "an agent used my browser and left nothing behind" is the property session 2 asked for, and
archive-plus-background-host is most of the way there.

### F9 — A stale `DevToolsActivePort` outlives the CDP session it belonged to. (verified)

CDP is **off** this launch (`cdpPort: 0`), yet the discovery file is still on disk, unchanged since
a previous session:

```
$ cat ~/Library/Application Support/crab-browser/DevToolsActivePort
64156
/devtools/browser/e8700ab7-a9d0-427e-b8b1-4359a1e79b84
$ stat -f "%Sm" DevToolsActivePort
Oct 23 01:06:30 2026        # the file
# app started 2026-10-23T18:49:33Z — 17 hours later
$ lsof -nP -iTCP:64156 -sTCP:LISTEN
# nothing listening
```

Session 1's §2.1 covered the port **re-minting on every launch**; this is the other half: when CDP
is *disabled* the file is neither updated nor removed, so a client that keys off
`DevToolsActivePort` (the documented discovery mechanism of §2 of session 2) finds a **dead port
owned by a previous launch** — the "second port nobody remembers", left behind 17 hours. `agent-surface.json`
is correct (`cdpPort: 0`); the file clients were told to read is the stale one.

*Not established:* whether this is by design (leave it for post-mortem) or an omission. It is not
in `SECURITY-REVIEW.md` or `FIELD-NOTES.md` as far as I can see.

### F10 — Could not establish (recorded, not assumed)

Three of the five questions this session opened were closed by running the tests rather than by
reasoning about them, which is the point of writing them down as questions:

- ~~**That a relaunch makes `capabilities` honest.**~~ **Observed — it does. See F1 and F11.**
- ~~**Whether a policy *denial* is audited.**~~ **Resolved — it is, under its own outcome. See F3.**
- ~~**Whether `click` works with the app frontmost.**~~ **Resolved — it does, and the same call is a
  silent no-op when it is not. See F5.** *(This one *inverted* my initial reading: the unfrontmost
  run had me writing "refused, or ineffective" when the truth is "works, and lies when it doesn't".)*
- ~~**The cause of the `type_text` discrepancy.**~~ **Resolved — the stale image. See F1.** The
  running app's catalogue omitted `type_text` (21 names, `type_text` absent; `crab exec type_text` →
  `"Unknown tool: type_text"`, refused **server-side** at `MCPServer.swift:237`, since `crab tools`
  reads `tools/list` from the server and not from a local list). After the rebuild the catalogue is
  **22** names with `type_text` present. The mtime that appeared to contradict this
  (`ToolCatalog.swift` `2026-10-23 17:14:07`, *earlier* than the `dist` binary's `17:37:17`) is
  explained by the image being older than **all** the file mtimes rather than newer than some — the
  build on disk was never the build in memory, so comparing source mtimes to the *disk* binary was
  never going to settle it.
- ~~**The cause of the concurrency race.**~~ **Resolved — the socket accepted one client at a time,
  and the CLI now retries. See F4 and §5.** *(I had claimed in F11 that it still reproduced on the
  fresh build; I had not tested that. Re-tested afterwards: 5/5 concurrent pairs clean.)*

### F11 — The verification run: rebuild, relaunch, re-measure. (verified)

F1 was left as an inference — "the running image is stale, so these readings describe a build nobody
can run" — with the repair asserted from source and not observed. This is the run that observes it,
and it is worth recording as a *method* because F1's whole lesson is that the method matters.

```
./scripts/bundle.sh          # rebuild + rebundle (dist/CrabScape.app, new binary)
pkill -9 -f CrabApp          # -9 required; CEF ignores SIGTERM
open dist/CrabScape.app
```

**Timing, the F1 check:** process start `Sat 24 Oct 14:59:50`, binary mtime `14:59:45` — the process
is now **5 seconds newer** than the binary. Compare with the session's opening reading, where it was
2h48m *older*. That comparison is the F1 rule, and it is the first thing worth checking next time.

**Everything stale in F1 corrected, and nothing else moved:**

| reading | stale image | fresh build |
|---|---|---|
| `read_only` | `true` | `false` |
| `tool_count` | `11` | `22` |
| `capabilities` array | absent | `["act:page","act:tabs(own)","read:page","read:sidebar"]` |
| `milestone` field | `"M4"` | absent |
| catalogue size | 21 | 22 |
| `type_text` | absent | present |
| `cdpPort` | `0` | `0` (unchanged — CDP still off) |

**Two earlier findings re-tested, so the results are not confounded with F1:**

- **F7 held.** `open_tab` on the fresh build left the window count at **1**. The no-focus-steal
  property is not a stale-image artifact.
- **F5 became testable** — but see F5's correction: the rebuild changed *two* things (the gate and
  the window focus), and I first reported only one of them.
- **F4 — not re-tested here, and I wrongly said it was.** The first version of this finding asserted
  that the concurrency race "still reproduced on the fresh build." I had not run that test. When I
  finally did, after reading §5, five concurrent pairs all succeeded: the CLI's retry closes it. The
  assertion is left visible in this paragraph rather than deleted, because writing a re-test I had
  not performed is the same error as F5's confound, and a field note that hides its own errors is
  not worth the paper.

**The lesson worth keeping, and it is about method twice over.** The rebuild and relaunch verified
F1 cleanly — the stale-image diagnosis was right, and `capabilities` and `type_text` both corrected
exactly as the source promised. A two-line mtime comparison cost about a minute and settled the
question that had made every other reading uncertain, so it belongs *before* the measuring, not
after.

But the same run also produced two errors that verification then caught, and both are one mistake
wearing two hats: **reporting a single cause from a change that moved more than one thing.**

- **F5.** I rebuilt *and* the app was frontmost, and I reported focus as the cause. The real cause was
  a gate on offscreen agent tabs that `3753e6e` removed (§5).
- **F4.** I wrote that the concurrency race "still reproduced on the fresh build" — and had not run
  the test. When I did, it was fixed.

So the durable rule is not just "record the build you measured"; it is also **"re-measure the thing
you are about to claim, and change one variable at a time."** F1 was caught by the engineer's
scratch-instance method; F5 and F4 were caught only because §5 existed to measure against. A field
note whose errors are corrected in the same file is worth more than one that reads as if it were
never wrong.

---

## 3. Minimal reproduction

```sh
CRAB=~/WebProjects/crab-browser/.build/debug/crab

# F1 — the running image vs the binary on disk
ps -o lstart= -p "$(python3 -c 'import json;print(json.load(open("'"$HOME"'/Library/Application Support/crab-browser/agent-surface.json"))["pid"])')"
stat -f "%Sm  %N" ~/WebProjects/crab-browser/dist/CrabScape.app/Contents/MacOS/CrabApp

# F1 — the surface contradicting itself
$CRAB exec capabilities | grep -E 'read_only|tool_count'
$CRAB tools | wc -l                  # 21, while capabilities says 11

# F3 — the audit covers the CLI
wc -l < "$HOME/Library/Application Support/crab-browser/audit.jsonl"

# F4 — the race
( $CRAB exec list_tabs & $CRAB exec list_tabs & wait )

# F5 — click reports success, page does not move
TAB=$($CRAB exec open_tab url='https://example.com/' --json | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"])' | python3 -c 'import sys,json;print(json.load(sys.stdin)["tab_id"])')
$CRAB exec get_element_handles tab_id="$TAB"
$CRAB exec get_active_context | grep -A2 '"tab"'
$CRAB exec click tab_id="$TAB" handle=eh_1
$CRAB exec get_tab tab_id="$TAB" | grep '"url"'      # unchanged
osascript -e 'tell application "System Events" to tell process "CrabApp" to return frontmost'   # false

# F9 — the stale discovery file
cat "$HOME/Library/Application Support/crab-browser/DevToolsActivePort"
lsof -nP -iTCP:"$(head -1 "$HOME/Library/Application Support/crab-browser/DevToolsActivePort")" -sTCP:LISTEN
```

---

## 4. Where each finding should land

> **Superseded in part by §5**, which the engineer added after reading the findings above. §5 records
> which findings were fixed, with its own measurements, run on a scratch instance
> (`CRAB_SUPPORT_DIR=/private/tmp/crab-scratch`) so the operator's browser was not disturbed. This
> section is left as written — it is what the findings looked like *before* the fixes — and where the
> two disagree, **§5 is the authority**. F4 and F5 below are the ones that moved.

A field-notes file is where a finding is *recorded*, not where it is *kept*. Proposed destinations:

| Finding | Belongs in |
|---|---|
| **F1** — running image older than the binary | **New**, and nowhere yet: a line in `FIELD-NOTES.md`'s reproduction preamble ("record pid **and** process start time, and compare with the binary's mtime"). Verified fixed by rebuild in F11 |
| **F2** — the read loop closes session 2's F2 | `AGENT-SURFACE.md` §7 — session 2's own table already says F2 is "**Closed** … `get_page_text` landed in M5b"; this is the confirming field evidence |
| **F3** — the CLI is audited, including denials | `AGENT-SURFACE.md` §7 / `SECURITY-REVIEW.md` — the audit-coverage claim, now measured for stdio **and** http, and across all three outcomes |
| **F4** — the concurrency race | **Fixed** — the CLI retries the one-client refusal (§5). My F11 claim that it "still reproduced" was untested; re-run afterwards, 5/5 concurrent pairs clean |
| **F5** — `click` reported success while delivering nothing | **Fixed** — the `notDisplayed`/`notFrontmost` gate was removed (§5, `3753e6e`), so agent tabs in the offscreen host act regardless of focus. The *report* problem (success for a no-op) is what remains worth a decision |
| **F6** — `crab` is not discoverable | **Fixed in the tree** — `scripts/install-cli.sh` (§5); **not yet run on this machine**, so `crab` still does not resolve |
| **F7** — `open_tab` does not steal focus | Worth **retiring** session 2's F4 as a CDP-only defect, in `ROADMAP.md` M4 gaps. Re-confirmed on the fresh build (F11) |
| **F8** — close is archive | nothing to do; recorded as the property it is |
| **F9** — the stale discovery file | `AGENT-SURFACE.md` §7, "What a CDP client should read" — it currently says to read `agent-surface.json` and to key reconnection on `pid`; that advice is right and `DevToolsActivePort` should be named as the trap it is |
| **F11** — rebuild/relaunch changed nothing but the stale readings | A **method** note, not a defect: fold the two-line mtime check into the field-note preamble alongside F1 |

**The one that should change a decision is F1, and it is a testing decision rather than a missing
feature.** Sessions 1 and 2 established that CDP needs discovery and reconnection discipline. F1 adds
that *any* session's notes can silently describe the wrong build, because `bundle.sh` replaces the
bundle underneath a live process and a pid alone cannot tell you that. Cheap fix, high value: put the
process start time and the binary mtime side by side at the top of every field note, the way sessions
1 and 2 put the port and pid.

**One correction to §5, on this machine's state.** §5's F1 row says "the operator's running image
still reports the old payload; it changes on relaunch" — that was true when written, and is no longer.
I relaunched the operator's browser at **14:59** as the approved F1 test (rebuild via
`./scripts/bundle.sh`, then `pkill -9 -f CrabApp` and `open dist/CrabScape.app`), so the running
process now reports `read_only: false`, `tool_count: 22` and the four capabilities. The operator's
browser has therefore been restarted once, and the built-and-run-in-place path — not the scratch
instance §5 used — is the one confirmed here. Rebuilding first mattered: relaunching without the
rebuild would have re-measured the same stale payload and "proved" the fix did nothing.

**And the one to celebrate is F7.** The strongest complaint in session 2 — that driving the browser
puts windows in front of the person — is a property of `Target.createTarget`, not of crab. Through
the authorized path, `open_tab` leaves the window count where it found it, `close_tab` archives
rather than deletes, and every call is audited. Session 2 could not reach that path and had to say
so; session 3 did, and the answer is that the designed surface behaves.

---

## 5. Follow-up — what changed after these notes

Recorded by the engineer, 2026-10-24, after the findings above. The original findings are left as
written; this section says which are fixed, which are now measured, and how.

**Verification method.** A **separate** `dist/CrabApp.app` was built from the current tree and run
with `CRAB_SUPPORT_DIR=/private/tmp/crab-scratch`, so the operator's running browser was never
relaunched or touched. The scratch instance was stopped afterwards. That is F1's lesson applied:
record the build under test.

| Finding | Status | Evidence |
|---|---|---|
| **F1** — running image older than the binary | **Fixed in the tree; verified on a fresh build** | The scratch build's `capabilities` returns `read_only: false`, `tool_count: 22`, and `capabilities: ["act:page","act:tabs(own)","read:page","read:sidebar"]`. The operator's running image still reports the old payload; it changes on relaunch. |
| **F2** — read loop works | unchanged | confirmed again on the scratch build |
| **F3** — are denials audited? | **Measured: yes** | `navigate` to `file:///etc/hosts` was denied (`navigate:file`), and the scratch `audit.jsonl` contains `{"outcome":"denied","tool":"navigate","transport":"stdio",…}`. |
| **F4** — concurrent `crab exec` race | **Fixed** | The CLI retries the one-client refusal (5 attempts, 100–500 ms backoff). Five concurrent pairs of `crab exec list_tabs` all returned data; none reported "the browser closed the connection". `crab help` now says the browser accepts one client at a time. |
| **F5** — `click` reports success, delivers nothing | **Fixed by removing the proxy gate** | The gate was the bug: an agent's tabs live in the offscreen host, and CEF's host input API reaches them regardless of app activation. `notDisplayed`/`notFrontmost` are gone; `click`/`type_text` act on the session's own tabs wherever they are. The element box is also scrolled into view before measuring, so a below-the-fold handle no longer produces a point outside the view. **Measured:** with the app `frontmost=false` and the tab offscreen, `click` produced `clicked:1`, `type_text` produced `typed:hello`, and the below-the-fold button produced `below:1`. |
| **F6** — `crab` not on PATH | **Fixed** | `scripts/install-cli.sh` builds and symlinks `crab` and `crab-mcp` into `~/.local/bin` (or `CRAB_BIN_DIR`), and prints the PATH line. README's shell block starts there. |
| **F7** — `open_tab` does not steal focus | unchanged | the good news stands |
| **F8** — close archives | unchanged | |
| **F9** — stale `DevToolsActivePort` | **Fixed; verified** | With CDP off, the app removes the file at launch. Verified on the scratch build: present before launch, absent after. |
| **F10** — `type_text` dating | **Resolved by the rebuild** | The fresh build's `crab tools` contains `type_text`; the old running image's 21-name catalogue omitted it. The mtime contradiction was a stale-image artefact, not a source disagreement. |

**Established since the first follow-up:** background driving works. The fixture test ran with the app
explicitly not frontmost and the agent's tab in the offscreen host; both verbs landed, and the
below-the-fold case proved the scroll fix. The remaining limit is non-ASCII/IME typing, documented in
`AgentPageActing`.

Committed as `a5b78d8` (the first pass) and the background-driving change that follows it. The gate is
939 tests (666 XCTest + 273 swift-testing), all passing.
