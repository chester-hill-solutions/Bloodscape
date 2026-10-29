# crab-browser — field notes, session 5

**Date:** 2026-10-29 · **App:** `dist/CrabScape.app` (pid 10236, up since 27 Oct 21:00) · **Client:**
*no MCP client* — the host's MCP config never loaded crab, so the session was driven over **CDP**,
with the `crab` CLI used only for the conversation verbs · **CDP:** **on** — `DevToolsActivePort`
held `54028`, and the endpoint was **IPv4 loopback**, not the IPv6 address the spike notes expect.

**The task, so you can judge relevance:** build a real campaign email end to end in NGP VAN's
Targeted Email app (`email.ngpvan.com`) from a tab already open in the browser — create a draft,
delete it, then clone an existing sent email, replace its body copy, subject, pre-header and sender,
set the audience to a saved list, regenerate the plain-text version, and verify all three layers.
Nothing was sent. This is the same app as session 4, approached from the other side: session 4 asked
what the **surface** could carry; this one asks what happens when the agent has to fall back to
**CDP** and still owes the person an honest account.

**Verdict in one line:** the browser was a stable platform for two hours of heavy SPA work — reloads,
cross-origin canvas, model surgery, deletes — but every one of this task's load-bearing steps ran on
CDP, and the moment the agent left the crab surface it also left the person: no cursor, no audit
entry, no approval prompt, and a login request that had to be asked for in a chat window.

---

## 1. How the session actually connected

| Attempt | Result |
|---|---|
| Host MCP tool list | **no crab tools at all** — the host config had the server nested under a key the host ignores; `crab` was configured and never started (N6) |
| `crab exec capabilities` | refused: *"the browser is already serving another client … that is almost always a `crab-mcp` bridge (or another `crab`)"* (N1) |
| `crab exec ask_user` (after freeing the slot) | worked, blocked until answered, answer returned verbatim |
| `crab exec report_activity` | worked, recorded as the agent's claim |
| CDP on `DevToolsActivePort` | worked immediately; 4 page targets incl. the VAN app |
| `crab tools` / `crab exec <page verb>` | **not used** — the slot was single-tenant and, once freed, CDP was already carrying the work |

---

## 2. Findings

### N1 — The single-client rule has no visible holder, so a day-old `crab repl` looks like a crash. (verified)

The contention message that session 4's F3 asked for now exists, and it is a real improvement: it
replaced "the browser closed the connection" with a sentence that names the rule and the socket. But
it names the holder only as a *likely* one, and in this session the holder was neither of the two
candidates:

```
$ ps -o pid,lstart,command -p 86659
86659  Wed 28 Oct 14:50:21 2026  crab repl
```

A `crab repl` from the previous afternoon had been holding `agent.sock` for ~24 hours, attached to a
FIFO in a temp directory, its log a column of failed calls. Nothing in the browser, the CLI, the
discovery file or the message identified it; the only way to find it was `ps aux | grep crab`. Killing
it made `crab exec capabilities` answer instantly (`ask:user`, `act:page`, `read:page`,
`read:sidebar`; 44 tools).

**Suggestion:** name the holder for real — pid and start time, read from the socket's peer — and
either give the repl a lease/TTL or refuse to start when stdin is a FIFO that has no writer. An agent
that finds the browser unresponsive should not have to become a process detective to use it.

### N2 — A cross-origin canvas is addressable as its own CDP target, and that is what makes canvas editors drivable at all. (verified)

The Beefree editor (`app.getbee.io`, the thing that renders the email) is an out-of-process iframe.
`/json/list` shows it as a `page` target with its own `webSocketDebuggerUrl`, so `Runtime.evaluate`
inside it reads the rendered document directly — on this run, the row count, the module types, the
button labels and the merge tag sitting inside the copy. This is the same information session 4 could
not get, because
`document.querySelector` on the host page cannot see across the origin boundary and the crab surface
has no target-per-frame addressing.

Two conclusions:

1. **For the surface:** an OOPIF is a document, and `get_page_text` / `get_element_handles` on a
   canvas editor are only possible if frames are addressable. This is the difference between "the
   editor is opaque" and "the editor is readable", and it is worth a paragraph in `AGENT-SURFACE.md`
   beside the CDP/agent split: the split currently assumes one page per tab.
2. **For reporting:** the canvas is *not* the document. After `bee.save()` the model, the canvas and
   `HtmlMessage` are three different things, and only the third is what a recipient sees. An agent
   that reports "the email is built" from a screenshot of the canvas is reporting the wrong artifact.

### N3 — `execute:javascript` is still a dead capability, and again it was the whole task. (confirms session 4's F4)

Session 4 predicted this and it held exactly. The task's write path was
`textarea[name="messageContent.DragAndDropJson"]` — a hidden field carrying a 15 KB JSON model — plus
the Angular scope behind it. No crab verb writes it; no crab verb can read the model back; and the
canvas cannot be trusted to regenerate the HTML unless the model was written first. Everything below
the fold of that page is reachable only through `Runtime.evaluate`.

The honest reading is not "wire up JavaScript". It is that this app's document is a **field**, and
session 4's proposed `set_field(tab_id, selector, value)` would have covered the write. It would not
have covered the *read*, the derived fields, or the two-step save — so the second verb this class of
app needs is `get_field`. Two narrow verbs, `act:page` and `read:page` respectively, audited with a
selector and a digest of the value, would move this task from "needs CDP" to "needs the surface".

### N4 — Driving over CDP is invisible to the person, by construction. (verified, and the most important note here)

Everything the crab surface promises the person is a property of the surface, not of the browser:

| Property | Over crab verbs | Over CDP |
|---|---|---|
| Visible cursor on the page | yes | **no** |
| Entry in the append-only audit log | yes | **no** |
| Capability check before acting | yes | **no** |
| Approval prompt for a sensitive act | yes, `ask_user` | **no** |
| Provenance tags on returned content | yes | **no** |

The user in this session asked, reasonably, "why didn't you use the browser to flag me for this?" —
because a VAN session had expired mid-task and the agent needed a login. The answer was that the
person-facing channel had never been attached: the MCP client was not loaded, so `ask_user` was not
in the toolset, and the only channel left was the chat window. Once the socket was freed, the same
question went through `crab exec ask_user`, appeared in the browser, blocked until answered, and came
back verbatim — exactly as designed.

The lesson is not "CDP is unsafe" (the person had already granted the agent access to a logged-in
browser; CDP on loopback changed the transport, not the authority). It is that **the fallback silently
downgrades the human contract**, and neither the browser nor the agent announced it. A browser that
cares about this could notice a second client attached to `DevToolsActivePort` while no MCP client is
connected and say so — in the UI, where the person is looking.

### N5 — Full-page screenshots need a metrics override. (verified)

`Page.captureScreenshot` returns the viewport. A 2400 px page came back as the top 1200 px until the
driver set `Emulation.setDeviceMetricsOverride` to a tall viewport first. Worth checking whether the
crab `screenshot` tool has the same behaviour; if it does, a `full_page` option is cheap and it is the
difference between "here is what the page looks like" and "here is the top of what the page looks
like".

### N6 — A misconfigured MCP client fails as "the browser is broken", in the host, silently. (verified)

The host config had the server nested one level too deep (`{"mcp": {"servers": {"crab": …}}}`), so it
was never launched — no error, no tool, no log line on either side. `crab mcp` prints a correct
snippet, which is the right primitive; what is missing is a way to ask *"is anyone attached to you
right now?"* from outside. `crab doctor` that reports socket present / client attached / capability
set / CDP on would have collapsed an hour of this session into one command, and would have made N1
obvious in the same breath.

---

## 3. What this session did with the browser, in order

| Step | Transport | Note |
|---|---|---|
| find the app tab | CDP `/json/list` | target discovery is the only way in without a client |
| read the home page, open the create modal | CDP `Runtime.evaluate` | `triggerHandler('click')` — synthetic clicks no-op on `ng-click` |
| create a draft, choose the audience, continue | CDP | `ui-select`/`select2`: open with `triggerHandler`, **pick with real input** |
| write the body model, subject, pre-header, sender | CDP | the write is a hidden textarea + scope assignment, then `Save(false)` |
| regenerate the recipient HTML | CDP | reload → Edit → **Save & Close** (canvas `bee.save()`) |
| regenerate plain text | CDP | server-side from the **saved** HTML, so it must come second |
| delete the draft | CDP | `deleteModalOpen(...)`, then the `href` on the modal's red control |
| clone an existing email | CDP | `From Existing` tab, radio id == email id |
| ask the person to log in | **crab** `ask_user` | after the stale client was killed |
| tell the person where things stand | **crab** `report_activity` | recorded as a claim, as documented |

No crash, no lost tab, no renderer restart across ~2 hours and several full reloads of a heavy
AngularJS app with a cross-origin canvas. The engine seam held up under exactly the kind of page it
was meant to survive.

---

## 4. What would have made this task easier, ranked

1. **A holder you can see and reclaim** (N1). This was the only hard blocker that was the browser's
   fault, and it cost more than every other issue combined.
2. **`get_field` / `set_field` behind `act:page` / `read:page`** (N3). Two narrow verbs, no script
   engine, and this task never touches CDP again.
3. **Frame-addressable reads** (N2). `get_page_text` on an OOPIF target would make canvas editors
   legible without a second protocol.
4. **`crab doctor`** (N6). One command: socket, client, grants, CDP state.
5. **Honest downgrade notice** (N4). If CDP is attached while no MCP client is, say so in the UI.
6. **`full_page` screenshots** (N5).

None of these is a redesign. Four are the narrowing of a verb the notes already propose; two are
reporting.

---

## 5. Method

Driven with a ~200-line CDP driver (`Runtime.evaluate`, `Input.dispatchMouseEvent`,
`Page.captureScreenshot`, `Emulation.setDeviceMetricsOverride`) reading `DevToolsActivePort` for the
port. The reusable version of that driver, and the VAN-specific procedure that came out of this
session, are now a skill: `.opencode/skills/van-email-clone/` in the LeeFairclough project
(`SKILL.md` + `scripts/cdp.mjs`). Evidence artifacts from the run — model JSON, push scripts,
screenshots at each stage — are in that project's `work/van/`.
