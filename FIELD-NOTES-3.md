# crab-browser — field notes, session 3

**Date:** 2026-10-24 · **App:** `dist/CrabScape.app` (running image **older than the binary on disk** — see F1)
· **Client:** `.build/debug/crab`, the developer front over the MCP socket · **Transport:** stdio
· **CDP: off** (`agent-surface.json` → `cdpPort: 0`, `cdpAddress: ""`)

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

**Not established:** that a relaunch fixes it. That is what the source says, and the mtimes and
string-absence agree, but I did not rebuild or relaunch (the app under test is the operator's), so
the repair is **inferred from source, not observed**. The decisive test is cheap and worth running
before the next session: relaunch, then re-read `capabilities` and expect `read_only: false` with a
`capabilities` array.

**What to do with this:** it is not a bug report, it is a *measurement validity* result. Sessions 1
and 2 recorded the port and pid so the notes were reproducible; this session adds that **pid is not
enough when the binary can be swapped underneath a live process**. Record the process start time
*and* the binary mtime, and compare them, because if the binary is newer the notes describe a build
nobody can run any more.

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
shape for context: **364 lines, `allowed` 344 / `failed` 20, `stdio` 343 / `http` 21** — so the
loopback HTTP transport is audited too (21 calls), and `failed` in this log means *the tool's own
answer was an error* (page read timed out, target did not exist), **not** a policy denial. There is
no `denied` outcome anywhere in the log yet.

*Not established:* whether a **denied** call is audited, since nothing in this log was denied. That
is the interesting case and it needs a deliberate denial to test.

### F4 — Two concurrent `crab exec` calls race, and one loses the connection. (reproduced)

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

*Not established:* whether the fault is the CLI opening a connection per call, the server's
"a fresh server per connection" design (`AgentSurfaceHost.swift:405`), or the socket accepting one
client at a time. Worth one line in the CLI's own help either way — an agent that fans out calls
will hit this on its first attempt at parallelism.

### F5 — `click` is not refused. It reports success and delivers nothing when the app is not frontmost. (verified)

The tool's summary says it is "**Refused** unless the tab is the selected tab of a pane in the
window's active space: CEF delivers input only to a displayed page." That gate **passed** and the
click still did nothing:

| step | result |
|---|---|
| `get_element_handles` on `example.com` | one `link`, `eh_1`, box `x:82 y:1334 w:82 h:19` |
| `get_active_context` | my tab **is** the active tab, in the active window and space |
| `click tab_id=… handle=eh_1` ×2 | `"Clicked the element."` + the point `(123, 1343.6)` both times |
| `get_tab` after each | `"url": "https://example.com/"` — **unchanged** |
| `osascript … frontmost` | **`false`** — `wezterm-gui` was frontmost |

So the documented precondition is **necessary but not sufficient**: it is a *proxy* for "a displayed
page", and the proxy can be satisfied while the real precondition — the app being frontmost/on
screen — is not. From the agent's side this is the worst shape a verb can have: **a success report
for an action that did not happen.** The project already knows this failure mode by name and has a
maintenance rule for it — `ToolCatalog.unimplemented` exists because "a served verb [was] found to
report an action that did not happen", and its only past occupant was `type_text`.

*Not established:* whether `click` would have worked with CrabApp frontmost. I did not bring it
forward (the operator's screen is theirs, and session 2's F4 is exactly about an agent putting
windows in front of a person), so this is recorded as **"allowed, reported, ineffective in this
configuration"** — not as "broken".

### F6 — `crab` is not on PATH and there is no way to put it there. (verified)

`which crab` → not found. The binary is `.build/debug/crab`, and `README.md:127` documents it only
by that relative path. `scripts/` holds `bundle.sh`, `check.sh`, `check-engine-seam.sh`,
`test-count.sh` — **no install target**, and nothing in the scripts mentions `PATH`. So a session
that arrives with the prompt's "`crab` is a client of its MCP surface" gets `command not found` and
has to find the repo first. Compare the attention the *app* bundle gets in `bundle.sh` (naming,
icon, re-sign, verify): the CLI is the developer/agent front door and it has no front-door step.
An `install` step that symlinks it, or one line in the CLI's `help` saying where it lives relative
to the socket, would close it.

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

- **That a relaunch makes `capabilities` honest.** Source says so; not rebuilt or relaunched (F1).
- **Whether a policy *denial* is audited.** No `denied` outcome exists in the log (F3).
- **The cause of the concurrency race** (F4) — CLI, server-per-connection, or the socket.
- **Whether `click` works with the app frontmost** (F5) — deliberately not provoked.
- **The cause of the `type_text` discrepancy**, which F1 now explains but does not prove: the running
  app's catalogue omits `type_text` (`crab tools` → 21 names, `type_text` absent; `crab exec
  type_text` → `"Unknown tool: type_text"`, refused **server-side** at `MCPServer.swift:237`,
  because `crab tools` reads `tools/list` from the server and not from a local list). The current
  source says `type_text` "left [the unimplemented] set and is served." If the running image predates
  that re-enable, F1 accounts for it exactly; I could not date the re-enable from the tree
  (`ToolCatalog.swift` mtime `2026-10-23 17:14:07` is *earlier* than the `dist` binary's `17:37:17`,
  which would predict the opposite). **Unresolved, and flagged rather than smoothed over** — the
  mtime and the observation disagree, and only a rebuild will say which is right.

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

A field-notes file is where a finding is *recorded*, not where it is *kept*. Proposed destinations:

| Finding | Belongs in |
|---|---|
| **F1** — running image older than the binary | **New**, and nowhere yet: a line in `FIELD-NOTES.md`'s reproduction preamble ("record pid **and** process start time, and compare with the binary's mtime") |
| **F2** — the read loop closes session 2's F2 | `AGENT-SURFACE.md` §7 — session 2's own table already says F2 is "**Closed** … `get_page_text` landed in M5b"; this is the confirming field evidence |
| **F3** — the CLI is audited | `AGENT-SURFACE.md` §7 / `SECURITY-REVIEW.md` — the audit-coverage claim, now measured for stdio **and** http |
| **F4** — the concurrency race | `ROADMAP.md` M4 gaps, next to the session-2 items |
| **F5** — `click` reports success, delivers nothing | **`ROADMAP.md` M4 gaps, and the `ToolCatalog.unimplemented` maintenance rule.** This is the same class as `type_text`: a served verb reporting an action that did not happen. The rule says the verb belongs in `unimplemented` until it "demonstrably reaches a page" — or the gate needs to test what it actually cares about (frontmost/displayed), not a proxy |
| **F6** — `crab` is not discoverable | `README.md` (a one-line install/symlink) or `scripts/` |
| **F7** — `open_tab` does not steal focus | Worth **retiring** session 2's F4 as a CDP-only defect, in `ROADMAP.md` M4 gaps |
| **F8** — close is archive | nothing to do; recorded as the property it is |
| **F9** — the stale discovery file | `AGENT-SURFACE.md` §7, "What a CDP client should read" — it currently says to read `agent-surface.json` and to key reconnection on `pid`; that advice is right and `DevToolsActivePort` should be named as the trap it is |
| **F10** — the unresolved `type_text` dating | `ROADMAP.md` M4 gaps, as an open question with the contradiction stated |

**The one that should change a decision is F1, and it is a testing decision rather than a missing
feature.** Sessions 1 and 2 established that CDP needs discovery and reconnection discipline. F1 adds
that *any* session's notes can silently describe the wrong build, because `bundle.sh` replaces the
bundle underneath a live process and a pid alone cannot tell you that. Cheap fix, high value: put the
process start time and the binary mtime side by side at the top of every field note, the way sessions
1 and 2 put the port and pid.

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
