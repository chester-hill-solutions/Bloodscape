# MCP protocol currency — what crab reports, what it costs, and what to do

Companion to `.plan/agent-landscape.md` §4. This is the design note for three changes to
crab's MCP surface. All three are small; one of them needs a decision from the person
before it can be built (§5).

Current state, verified in source:

- `Sources/AgentSurface/MCPServer.swift:64` — `protocolVersion = "2024-11-05"`, with the
  comment: "Reported rather than negotiated: M4 has exactly one revision to offer, so
  echoing a client's version would be a claim we could not keep."
- `MCPServer.swift:182` — agent doctrine is a ~1,700-character `instructions` string
  inside `initialize`.
- `MCPServer.swift:285` — `structuredContent` is emitted for failures (a 2025-06-18
  feature, on a server claiming 2024-11-05).
- `tools/list` emits only `name`, `description`, `inputSchema` (`MCPServer.swift:215-219`)
  — no `outputSchema`, no `annotations`, and no `title`. `ToolDescriptor.title` exists and
  is **dropped on the floor**; `title` is the 2025-06-18 field a host shows as the tool's
  display name, so its absence is a separate, smaller version-dependent loss.

---

## 1. What has been added since 2024-11-05

| Revision | Additions that matter to crab |
|---|---|
| 2025-03-26 | Streamable HTTP; OAuth 2.1 framework; **tool `annotations`** (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`); progress notifications with a message |
| 2025-06-18 | **structured tool output** (`outputSchema` + `structuredContent`); **elicitation** (form mode); **resource links** in tool results; `title` on tools; removed JSON-RPC batching; OAuth resource-server classification |
| 2025-11-25 | **URL-mode elicitation** (sensitive out-of-band interaction); **tasks** — "tracking durable requests with polling and deferred result retrieval"; richer enum schemas for elicitation; icons as metadata; sampling with `tools`; tool-name guidance; JSON Schema 2020-12 as the default dialect |

Three of these are not new features for crab — they are **names for things crab already
built by hand**:

| MCP primitive | crab's private equivalent |
|---|---|
| Form-mode elicitation | `ask_user`, `request_permission` |
| URL-mode elicitation | the planned hand-off to a tab (`browse-learnings.md` §2.2) |
| `notifications/elicitation/complete` + `elicitationId` | `pt_*` person turns + `notifications/crab/person_turn` |
| Tasks (durable, pollable) | `submit_work` / `list_work` review, long browser work |

That is the argument in one line: **crab has been re-deriving a standard it does not
advertise.** Every custom wire is a client that cannot use it.

---

## 2. What the current claim costs

1. **Tool annotations.** A host that reads `readOnlyHint` will not mark `get_page_text`
   as safe to run without approval, and will treat it the same as `close_tab`. crab
   already knows this distinction exactly (`SessionGrant` classification:
   `read:page` vs `act:tabs(own)` vs `act:page`), and currently withholds it.
2. **`outputSchema`.** A host cannot build a typed call for `screenshot` or parse
   `get_dom_outline` without trial and error. `ToolDescriptor` already carries a JSON
   `inputSchema` as text; the output side is unstructured by design, not by choice.
3. **Elicitation.** Because the client is told the server speaks 2024-11-05, no client
   will offer the `elicitation` capability; crab will never be asked, and never ask.
   crab's own UI is the only place a person can be reached — which is fine for crab's
   own surface and wrong for every other host crab runs under.
4. **Tasks.** Long browser work is exactly the "durable request with deferred result
   retrieval" case. crab instead invents polling verbs.

The stated rationale for reporting rather than negotiating was: an honest mismatch beats
a handshake that succeeds and breaks later. That is still true — **for a server with one
revision.** It stops being true the moment there are two, and it is currently being paid
for by every client on every connection.

---

## 3. Change A — negotiate, with a stated floor

Design:

- Implement **two** revisions honestly: `2025-11-25` and `2024-11-05`.
- On `initialize`, read `params.protocolVersion`. If it is one we implement, echo it. If
  it is newer, reply with the highest we implement (`2025-11-25`) — which the spec
  requires, and which is what "negotiation" means. If it is older than the floor, reply
  with the floor and let the client decide.
- Keep the honesty property that motivated the original comment by making the
  **capability object** the contract, not the version string: advertise `tools` always,
  `elicitation` only when the client declared it, and nothing we do not implement.
- Log the negotiated revision on the session so `doctor`-style diagnostics can show it —
  a mismatch is otherwise invisible until a feature silently does not fire.

Then, in the same change:

- **`annotations` on every tool**, derived from the descriptor rather than typed per
  tool, so it cannot drift: `readOnlyHint` = descriptor is `read:page`-class,
  `destructiveHint` = the tool can close/remove/destroy (`close_tab`, `close_split`,
  `cancel_surface`), `openWorldHint` = the tool reaches the network, `idempotentHint`
  = true only where re-running is genuinely harmless. **A wrong annotation is worse than
  none** — it is a promise a host will act on, so each one should be asserted in
  `Tests/` against the `PolicyEngine` classification.
- **`title` on every tool**, straight from `ToolDescriptor.title` — it already exists and is
  currently dropped. Free, and it is what a host shows a person in an approval prompt.
- **`outputSchema`** for the tools with a stable shape: the `ToolResult` envelope is
  already uniform, so declare `{ tool, provenance, data, note, callID }` once and let
  `data` stay `string`-encoded where it is freeform. This is deliberately modest: it
  gives hosts a typed envelope without forcing every payload into a schema.

**Acceptance:** a client asking for `2025-11-25` gets `2025-11-25` and sees
`annotations` and `outputSchema`; a client asking for `2024-11-05` gets `2024-11-05` and
sees neither; a client asking for `2099-01-01` gets `2025-11-25`, not a lie; a test pins
each annotation to its `PolicyEngine` class.

---

## 4. Change B — elicitation, in both modes

### 4.1 Form mode → `ask_user` and `request_permission`

MCP's `elicitation/create` with `mode: "form"` and a `requestedSchema` is `ask_user`
(flat primitive properties: string, number, boolean, enum). The mapping is close enough
that the *tool* can stay and the *transport* gain a standard path:

- If the client declared `elicitation.form`, route `ask_user` through
  `elicitation/create` so the question renders in the host's own UI.
- If not, keep today's path (crab's browser UI + the durable turn queue).
- Keep the turn queue either way. It is strictly better for the person (durable,
  addressable, survives disconnect, carries page context); elicitation is better for
  *other hosts*. Both, not either.

### 4.2 URL mode → the hand-off

URL-mode elicitation is the closest thing in any standard to the hand-off designed in
`browse-learnings.md` §2.2, and it settles several questions by fiat:

- `elicitationId` — an addressable id per request, echoed in
  `notifications/elicitation/complete`. crab's `pt_*` turn ids already do this; the
  standard name is now available.
- A **three-action response**: `accept` / `decline` / `cancel`. This is better than a
  boolean and better than "the answer comes back verbatim", because "the person closed
  the tab" is a distinct outcome from "the person said no".
- The client **must show the full URL**, must **not** pre-fetch it, must **not** open it
  without consent, and must open it in a way the client and the model cannot inspect.
  For crab the mapped rule is sharper and already true: the hand-off happens *in crab's
  own browser*, in a tab the agent cannot read while the person works in it.
- `URLElicitationRequiredError` (`-32042`), carrying the list of required elicitations,
  is a retryable "a person must act" error. That is a better failure shape than crab's
  current `missing_capability` for this case: it tells the caller *what to do next* and
  that the original call can be retried.

**Decision needed (§6, Q1):** `ask_user` currently returns the answer as text. Adopting
the three-action model changes a shipped wire shape. Options: (a) add the action to
`structuredContent` and keep the text as-is; (b) add an optional `action` envelope and
return the text inside it; (c) leave `ask_user` alone and apply the model only to the new
hand-off. (a) is additive and probably right.

**Also decide:** whether the hand-off is a *new tool* or a mode. MCP would model it as a
mode of elicitation (a request, not a tool call). crab's surface is a tool catalogue, so
a tool is the natural fit — but then crab has both a request-shaped and a tool-shaped
way to reach a person. Pick one and write it down.

### 4.3 Security rules that transfer verbatim

From the spec, and worth copying into `AGENT-SURFACE.md` because they are *rules*, not
implementation notes:

> Servers **MUST NOT** use form mode elicitation to request sensitive information such as
> passwords, API keys, access tokens, or payment credentials.

> Clients **MUST NOT** open the URL without explicit consent from the user. […] **MUST**
> show the full URL to the user for examination before consent. […] **MUST** open the URL
> […] in a secure manner that does not enable the client or LLM to inspect the content or
> user inputs.

For crab the first rule means: `ask_user` must never be the path by which a password
reaches the agent, and the hand-off exists precisely so it isn't. The second is already
crab's architecture — the agent cannot read a tab it does not own — and should be stated
as the reason rather than left implicit.

---

## 5. Change C — doctrine out of the handshake

`MCPServer.swift:182` is one run-on sentence carrying: cooperation rules, page-session
selection, turn polling, work review, and the purchase/submission caveat. It is
unversioned, undiffable, and pinned by no test. Chrome DevTools MCP ships seven skills and
warns that "outdated skills can tell your agent to use tools or parameters that changed";
browse ships one `SKILL.md` and opens with a loop ("inspect, act, verify") rather than a
tool list.

Design:

- Move the doctrine to `skills/crab/SKILL.md` (WS-N already plans this; this is the
  protocol-side reason to do it now).
- Keep `instructions` **short**: one line naming the skill and the single loop. The
  handshake is a place for orientation, not for a manual.
- Add a test that fails when a skill mentions a tool name not in `ToolCatalog.all`, and
  when `ToolCatalog.all` gains a tool the skill never mentions — in both directions. That
  is Chrome's drift warning made mechanical. crab's catalogue is already pinned by tests;
  the doctrine is the only part of the surface that is not.

---

## 6. Deferred — tasks

`2025-11-25`'s experimental tasks (durable request, polling, deferred result) overlap
`submit_work`/`list_work` and the long-execute case. Do **not** adopt yet: it is
experimental, it is a large conceptual change to how a call completes, and crab's own
review flow is richer (it carries page context the spec has no field for). Revisit when
the revision after 2025-11-25 lands or when tasks leave experimental status. Note it in
`AGENT-SURFACE.md` so the omission is a decision, not an oversight.

---

## 7. Open decisions

**Filed as:** #5 (negotiation, `title`, annotations, `outputSchema`) · #10 (the `ask_user`
action shape, Q1) · #9 (hand-off tool vs elicitation mode, Q2, carried into its own
"decisions recorded before build" list). Q3 (pinning a revision per session) is folded into
\#5's acceptance criteria; Q4 (assert annotations, do not author them) is an implementation
constraint in the same issue.

1. **`ask_user`'s return shape** — additive `action` in `structuredContent` (a), a new
   envelope (b), or hand-off only (c)? Recommend (a).
2. **Hand-off: tool or elicitation mode?** Also decides whether it is a 59th verb.
3. **May the negotiated revision be pinned per session?** A host that needs stability
   (an eval harness, a CI run) benefits from forcing `2024-11-05` to reproduce a bug.
4. **Do annotations get asserted against `PolicyEngine`, or authored per tool?**
   Asserted. A hand-authored annotation is a second source of truth for the same fact.

---

## 8. Sources

- MCP specification, 2025-11-25 changelog:
  `modelcontextprotocol.io/specification/2025-11-25/changelog` (authorization, icons,
  tool-name guidance, elicitation enums, URL-mode elicitation, sampling with tools, tasks).
- MCP specification, elicitation:
  `modelcontextprotocol.io/specification/2025-11-25/client/elicitation` (form vs URL mode,
  the sensitive-information prohibition, `URLElicitationRequiredError`, client URL rules).
- `browse` — `cli/test/mcp-protocol.test.ts` negotiates `2025-11-25` and `2026-07-28`.
- Chrome DevTools MCP — README, skills table and the skill-versioning warning.
