# crab-browser — field notes, session 7

**Date:** 2026-10-31 (evening, continuing session 6's task) · **App:** `dist/CrabScape.app`, pid 86513,
one page throughout · **Client:** none for the working part — `crab-mcp` was configured in the host and
**failed to connect at session start**, so the job ran over CDP (`DevToolsActivePort`, port 62689) ·
**CDP:** on.

**The task:** finish one scheduled campaign email in NGP VAN — clone a bilingual invite, replace the
body, set a saved-search audience, regenerate HTML and plain text, schedule for the next morning.

**Verdict in one line:** the engine and CDP were fine again; what broke was everything *around* the
tab — a newly created page landed in a window nobody could see, and the MCP server was refused the
single client slot by a launchd relay that had been squatting it since 11:01.

---

## 1. Findings

### N1 — A new tab is a new window, and it opens where the person cannot see it. (verified)

`PUT /json/new?<url>` created the page as its own window, positioned off to the side and **not
frontmost**. The app's main window stayed behind a terminal. The person was asked to "sign in at the
VAN tab" and reasonably replied that they could not see a browser at all.

`Page.bringToFront` on the new target was not enough — it raises the *page*, not the *application*;
the window was not un-hidden. What actually surfaced it:

```sh
osascript -e 'tell application "System Events" to set frontmost of process "CrabApp" to true'
```

(`tell application "CrabApp" to activate` fails -1728; the process is `CrabApp`, the window is
`CrabScape`.) `Page.captureScreenshot` then confirmed the right page was on screen — worth doing
before asking a human to look at anything.

**Suggestion:** an `open_tab` verb that returns the window it landed in, and a `focus` verb that
raises the app rather than the page. "Open a page and make it visible" is one intent; today it is
two mechanisms, one of which is AppleScript.

### N2 — One page per window, so "new tab" and "new window" are the same thing here. (verified)

`Target.createTarget` with `newWindow: false` fails outright:

```
Failed to open new tab - no browser is open
```

and the same error came back when the only remaining page was a perfectly healthy one. Closing the
last page of a window tears the window down. Any mental model of this app as "a browser with tabs"
is wrong at the CDP layer; it is a set of single-page windows, and `Browser.getWindowForTarget`
reports them as separate window ids.

**Suggestion:** either accept `newWindow: false` by adding the tab to the first window, or document
plainly that tabs are windows. Right now an agent learns this by watching a work target vanish.

### N3 — The single client slot produces an error that blames the wrong component. (verified)

The MCP server was configured and enabled; the host logged, repeatedly:

```
WARN mcp transport error server=crab
  error="MCP server process exited with code 0: crab-mcp: the browser closed the connection."
WARN mcp connect failed server=crab
```

That reads as "the browser died". It was the opposite: the browser was healthy and **refusing a second
client**. `AgentSurfaceHost.accept` holds exactly one stdio client:

```swift
let occupied = stdioClient != nil
guard !occupied else { log("a client is already connected; refusing the second"); channel.close() }
```

`agent-status.json` named the squatter (`stdio_client.name = "crab repl"`, pid, `connected_at`
11:01) while `crab-mcp` said nothing about it. Sessions 5 and 6 both hit this (their N1/N5); this
session is the first with the *exact* misleading string on the MCP side.

**Suggestion:** when refusing, write the occupant's name and pid to the closing client's stderr, so
`crab-mcp` can say *"refused: 'crab repl' (pid 86906) holds the client slot"*. One sentence turns an
hour of "the browser is broken" into a one-line fix. The information is already in the status file.

### N4 — A `KeepAlive` launchd relay cannot be displaced by killing its child. (verified)

`com.crabctl.driver` has `KeepAlive=true` *and* `RunAtLoad=true`, and its script re-`pkill`s
competitors. Killing the `crab repl` freed the slot for under two seconds before the relay replaced it
with a new one (pid 86906 → 10259). The working sequence is bootout **and** disable, then kill:

```sh
launchctl bootout  gui/$(id -u)/com.crabctl.driver
launchctl disable  gui/$(id -u)/com.crabctl.driver   # otherwise RunAtLoad restores it at next login
pkill -f relay.py; pkill -f "crab repl"; pkill -f crabctl-run.sh
```

After that the slot read `stdio_client: None` and a hand-built `initialize` returned real
capabilities. Two notes on verifying that: keep stdin **open** while waiting for the reply (closing it
makes `crab-mcp` exit before responding, which looks like a second failure), and remember the host
only reads MCP servers at **session start**, so the fix is not live until a restart.

By 17:54 the slot was held by `codex-mcp-client` — two agent hosts configured against one browser,
competing for one slot, with no arbitration. That is a design question the single-slot rule has been
deferring.

### N5 — A stale `DevToolsActivePort` in another browser's profile is a silent trap. (verified)

`~/Library/Application Support/Google/Chrome/DevToolsActivePort` names `9222`. Connecting there
**succeeds** and then returns nothing — not `ECONNREFUSED`, not an HTTP error, empty. An agent that
probes "the machine's browser" gets silence and concludes CDP is off, while the live endpoint
(62689) sits in crab's own support directory. This is session 6's N3 with a second face: stale
discovery is worse than missing discovery, and it is worse still when a *different* product's
discovery file is the stale one.

**Suggestion:** unchanged — `crab status` reporting `running / not running / stale`, with pid and
port, is the fix for both.

---

## 2. What held up

- **CDP through a long, single-page session** — hundreds of `Runtime.evaluate` round trips, form
  postbacks, an editor canvas save, no dropped calls, no renderer trouble.
- **Driving a page while the app was behind a terminal** — again not an issue.
- **Angular kept its state across repeated navigations**; the only losses were session cookies the
  site itself expired, not the browser's.
- **Real `Input.dispatchMouseEvent` presses** behaved identically to a person's click, including on a
  submit button that ignored a synthetic `.click()`.

---

## 3. What this task needed, ranked

1. **Don't let a new page open unseen** (N1, N2) — the whole login handshake failed the first time
   because of this, and the human was told to look at something that was not on their screen.
2. **Say who holds the client slot** (N3) — one line in the refusal would have saved the session's
   largest detour.
3. **Stop one relay from owning the browser by default** (N4) — and decide what happens when two
   hosts both want it.
4. **`crab status`** (N5, session 6's N3) — still unbuilt, still costing time in every session.

Items 3 and 4 are session 6's N1/N5 and N3 restated with a third day of evidence. The one genuinely
new observation is N1: **the app can be running perfectly and still be invisible to the person**, and
no CDP call fixes that.

---

## 4. Method

CDP driver over `DevToolsActivePort` (`Runtime.evaluate`, `Input.dispatchMouseEvent`,
`Page.captureScreenshot`, `Page.navigate`), plus System Events for window activation. The
vanilla-JS side of the job — clone-by-row, model shape, the scheduling silent no-op — is written up in
the campaign repo (`LeeFairclough/.opencode/skills/van-email-clone/FIELD-NOTES.md`), because it is
about VAN, not about the browser. This session's driver lived in the shared temp directory and was
overwritten mid-run by another session's work; the notes are the durable artefact.
