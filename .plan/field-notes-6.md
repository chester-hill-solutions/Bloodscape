# Field notes 6 — remediation plan

Status: **I1–I3 landed 2026-10-31; I4 deferred.** Source:
[`FIELD-NOTES-6.md`](../FIELD-NOTES-6.md) — two days of real campaign work in NGP VAN and HubSpot,
driven over CDP because no MCP client attached and a durable `crab repl` held the single slot.

This file turns the seven session-6 findings into decisions. It does not restate them. The summary
workstream is **WS-I** in [`MASTER-PLAN.md`](../MASTER-PLAN.md).

---

## 1. What the session establishes

1. **The browser held.** Two relaunches, several hundred navigations and dozens of full page
   postbacks produced no renderer crash, lost tab or zombie process; session restore returned stable
   tab ids. The engine is not the gap.
2. **The surface was unreachable, not absent.** The host had no MCP client, and the repl that held
   the slot could not carry a sentence. Two of the three human interventions were "log in again",
   both of which should have been `ask_user`.
3. **Two findings were already fixed before the session was written up.** The notes say frames and
   full-page screenshots have no verb; the current tree has `list_frames`, `frame_id` on the page
   reads and field verbs, and `screenshot.full_page` (WS-G S8–S11). The likely cause is an older
   bundle on the field machine, but the honest conclusion is that **the surface's discoverability is
   part of the gap**: a capability nobody can find is not a capability.

---

## 2. Finding → decision

| Finding | Decision | Evidence / next step |
|---|---|---|
| **N1** repl values cannot contain spaces | **I1 — built.** `CLIArguments.tokenize` accepts single/double quotes, escapes and empty quoted values; the repl uses it. `replHelp` shows a quoted `ask_user`. | Unit tests for quoted values, escapes and an unterminated quote. Live: `search_history query="hello world"` returned `"query" : "hello world"` instead of `Argument 'is' is not key=value`. |
| **N2** OOPIF has no verb | **Already built (S8–S10); document it.** `list_frames`, `frame_id` on `get_page_text`/`get_dom_outline`/`get_element_handles`/`get_field`/`set_field`/`wait_for_selector`, and frame handles. | `scripts/frame-smoke.sh` on the current bundle: 3 frames, correct parentage, cross-origin text differs, cross-origin field write round-trips, cross-origin handle click lands. |
| **N3** no `crab status` | **I2 — built.** `crab status [--json]` prints health, browser pid/start age, socket path/mode, holder name/pid, CDP address/port and a repair line only when unhealthy. Same file reads and exit codes as `doctor`; it never opens the socket. | Live output below; unit tests for the healthy, held and no-browser forms. |
| **N4** person contract degraded | **Addressed by I1 plus the existing `ask_user`.** A login request is now a quoted question from the repl. The browser still cannot know a site logged out; that is a page fact, not browser state. | No new code; the docs point at the quoted form. |
| **N5** one writer excludes read-only diagnosis | **I3 — built.** A second socket `agent.sock.read` with a fixed `read:sidebar` + `read:page` grant; `crab exec --read-only` / `crab repl --read-only`; status names the reader. | Policy tests refuse every mutating tool; live writer + reader, denial, status, reader-only health and writer-kill all verified. `.plan/read-only-client.md`. |
| **N6** full-page screenshot missing | **Already built (S11); document it.** | `scripts/fullpage-smoke.sh` on the current bundle: 2100 px page captured at 2121; 30 000 px page clamped to 16 000 and marked truncated; `innerHeight` restored to 768. |
| **N7** no account identity | **I4 — deferred.** "Which portal is this tab?" is site-specific. A guessed identity is worse than none (acting in the wrong ad account). The surface exposes tab/profile/space identity today; site identity needs a declared provider, not a heuristic. | No build until a provider or a page-declared marker exists. |

---

## 3. I3 — the read-only second client (built)

The single-client rule is a **safety property**, not an implementation detail: one writer means one
session owns the tabs, one grant, one audit trail, and no second agent racing a click. A read-only
connection would not be allowed to call any `act:*` verb, `ask_user`, `submit_work`, or `select_page_session`,
and it would still be scoped to the agent profile.

Options, in preference order:

1. **A second socket (`agent-read.sock`)** published in discovery/status, served by the same host
   with a fixed read-only grant. The write socket keeps its one-writer rule unchanged. The read
   socket is `0600`, no token, same profile scoping, and every call is audited with
   `read_only: true`. This is the smallest change to the existing accept path and the easiest to
   reason about.
2. **Multiplex the existing socket**: accept a second connection, complete the MCP handshake, and
   refuse `initialize` unless it asks for read-only. More code in the accept/session lifecycle and a
   wider failure surface at exactly the boundary the project is most careful about.
3. **Files only** (`crab status` / `doctor`): already built. It answers "is it healthy" but not
   "what tabs exist", so it does not close N5.

**Stop-condition:** if the read-only path cannot be shown to refuse every mutating tool *before*
dispatch (a policy test, not a UI test), do not ship it. The field note is a request for diagnosis,
not for a second writer.

---

## 4. Acceptance run for I1/I2 (2026-10-31)

```
$ crab status
crab status
health:    healthy
browser:   running, pid 91105, started 2026-10-31 11:18 (7s ago)
socket:    …/agent.sock — mode 0600
client:    none
cdp:       off
exit=0

$ printf 'search_history query="hello world"\nquit\n' | crab repl
crab> History titles and addresses were authored by the pages they came from.
crab> {
  "count" : 0,
  "entries" : [ ],
  "query" : "hello world"
}
```

`frame-smoke.sh` and `fullpage-smoke.sh` both pass on the same bundle, which is the answer to N2/N6:
the verbs exist; the field machine was not running them.
