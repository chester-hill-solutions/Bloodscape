# Agent landscape — what leaders are doing that crab has not considered

Filed after mining BrowserOS, `anomalyco/browse`, and Stagehand's eval harness. This
document is deliberately *only* the material those three did not cover. The test for
inclusion was mechanical: a topic goes in here only if a grep of `.plan/` and the repo
root returns nothing for it, and only if it changes a decision crab has not already
made.

Checked and excluded because they are already in `.plan/`:
human handoff (WS-O), legibility/replay (WS-P, gated by DEC-B3), retrieval economics
(WS-L), agent skills and onboarding (WS-N), composite `run` (WS-J), change readback
(WS-K), separate agent profile and space (`HANDOVER.md:36`, verified isolated both
directions), DOM-vs-aria-snapshot retrieval (crab's `get_dom_outline` /
`get_distilled_dom` already occupy that ground), and the eval spine itself
(`.plan/agent-benchmark.md`).

---

## 0. The one-paragraph version

Five things. **The largest gap is evidence**: Chrome's own agent server exposes console
messages with source-mapped stacks, network requests and performance traces, and crab
has 58 verbs and not one of them can answer "why did this page fail" or "did the request
actually leave". **The most interesting theory is value provenance**: CaMeL's insight is
that a capability model is not enough, because the *page* can hand you the string that
becomes your next action's argument — and crab's typed argument surface is the best
place anyone has to enforce that. **The most consequential trend is outward delegation**:
the web is standardising how an agent proves *on whose behalf* it acts (AP2 mandates,
Web Bot Auth signatures, Cross App Access token exchange), and crab's grant stops at the
process boundary. **The cheapest real defect is protocol currency**: crab reports MCP
`2024-11-05` while the spec is at `2025-11-25`, so every client negotiates down past
elicitation, `outputSchema` and resource links — and crab then rebuilds elicitation
by hand as `ask_user`/person-turns. **And the most humbling is measurement**: the field
does not invent task suites, it uses three published ones and argues about the judge,
while crab's plan is about to invent its own corpus and report a number nobody can
compare to Operator's 43%.

---

## 1. The evidence layer: agents that can see *why* a page failed

**Who.** Chrome DevTools MCP (`ChromeDevTools/chrome-devtools-mcp`) — shipped by the
Chrome team, and the server Google recommends building a "browser subagent" on.

**What it exposes that crab does not.** From its README, verbatim: "Analyze network
requests, take screenshots and check browser console messages (**with source-mapped
stack traces**)", plus recorded performance traces with "actionable performance
insights", CrUX field data, memory-leak debugging and accessibility audits. It ships
seven skills, one of which is `cookie-debugging` and another `a11y-debugging`.

**Why this is a gap and not a feature request.** crab's surface is genuinely strong on
*content* — `get_page_text`, `get_distilled_dom`, `get_dom_outline`, `read_table`,
`grep_page`, `get_element_handles`, `screenshot`, `element_at_point`. It has **no verb
that reads a console message, a network request, or a timing**. Verified: no `console`,
`network`, `performance` or `lighthouse` tool in `Sources/AgentSurface/ToolCatalog.swift`.

That matters because the thing crab is *for* is an agent completing a task and checking
its own work. The readback in WS-K proves the DOM changed. It cannot prove:

- the click fired a request that succeeded (vs a 500 the page swallowed),
- the console holds the `TypeError` that explains why a form did not submit,
- the page took 4 s to become interactive, so the next read raced it,
- a resource was blocked, so the element the agent wanted never existed.

browse hit the same wall from the other side and answered it with prose:
`page-recovery.ts` tells the agent "the debugger dropped because a PDF opened", because
it could not let it *look*. Chrome lets its agent look. Crab owns the engine and still
does not.

**What to do.** Three read-only verbs behind the existing engine seam:
`get_console` (bounded ring buffer, level filter, source-mapped where the engine
provides it), `get_network` (request list with status/timing/type, bodies opt-in and
size-capped), `get_performance` (a trace summary or metrics snapshot, not a trace file).
All `read:page`, all bounded by the same 4 MiB wire limit, all refused on tabs the
session does not own. The interesting design question is not the verbs, it is
**retention**: console and network buffers must be small, per-tab, and cleared on
navigation, or crab becomes a keylogger for pages.

---

## 2. Value provenance: the page must not be able to write your next argument

**Who.** Google DeepMind, "Defeating Prompt Injections by Design" (CaMeL,
`arXiv:2503.18813`, cited ~600×). Also the general "lethal trifecta" framing that the
field converged on: private data + untrusted content + an outbound channel.

**The idea crab has not considered.** A capability model (crab's `SessionGrant`) answers
*what may this session do*. CaMeL answers a second question: *may this particular value
be used to decide it*. It splits the agent into a privileged planner and a quarantined
reader that touches untrusted text, and enforces a data-flow policy with per-value
provenance: text that came from the page is tagged, and the interpreter refuses to let a
tagged value become an argument to a consequential call (a recipient, a URL, an amount,
a recipient field) unless it matches the plan.

**Correction to an earlier draft of this section:** crab has more of this than expected.
Every result is already tagged. `ToolProvenance` (`ToolCatalog.swift:12`) has exactly the
three values CaMeL needs — `appState` (trusted), `pageContent` ("**Attacker-controlled**"),
`agentAuthored` — and every `ToolResult` carries "the *most* untrusted provenance present
in `data`". `run` composes it across steps via `leastTrusted`
(`AgentSurfaceHost.swift:3174`), so an envelope that embeds one page read is labelled
`pageContent` even if five other steps were app state. The taxonomy and the taint
propagation into envelopes both exist, and were deliberately shipped with the first tool
rather than retrofitted:

> A bare string would have to be retrofitted with provenance later, and by then callers
> would already depend on the string shape.

**What does not exist is the enforcement half.** Nothing ever reads the label back. A
`pageContent` result can be pasted verbatim into the next call's `value`, `url` or
`question` and the policy engine will not notice — it judges the session's capability,
not the value's origin. `answer_turn` refuses agent-supplied source URLs and
`submit_work` separates claims from observations, but those are two hand-written rules,
not a general one. So the gap is narrower and better-shaped than a greenfield feature:
crab already publishes the provenance; CaMeL supplies the missing rule about what a
`pageContent` value may not become.

**Why crab is unusually well placed.** browse cannot do this: it takes arbitrary code, so
"which value reached which argument" is a runtime data-flow problem, and their sandbox is
explicitly "not a security boundary". Crab takes *typed arguments*. When `fill` is called
with `tab_id: tb_123`, `ref: e4`, `value: "…"`, the server can know exactly which values
came from a page read and which the model authored — because `run` already validates every
step before dispatch and every argument is a scalar string.

**What to do (design, not build yet).** A `derived_from` tag on the envelope for values
the caller passes back, so the model can say "this string came from `grep_page` on tab
X"; a policy rule that a page-derived value may not be used for: a navigation host
outside the session's allowlist, a `file:` path, a capability request, a payment or
submission confirmation, or a profile switch. Note the limit honestly — an LLM that
rewrites the string in its own words defeats tagging, which is exactly why CaMeL's
authors say it must be paired with a *quarantined* reader, and why "ten months after
CaMeL, secure agents are still rare". This is a two-year direction, not a ticket.

---

## 3. Delegation the *web* can verify

**Who.** Google's Agent Payments Protocol (AP2, with PayPal and 60+ partners) and its
signed Intent / Cart / Payment **mandates** bound as verifiable credentials (SD-JWT in
v0.2); Cloudflare's **Web Bot Auth** (RFC 9421 HTTP message signatures plus a public-key
directory); the Agentic Commerce Protocol with Stripe; Okta/Auth0/Descope **Cross App
Access** for agent-to-app token exchange.

**The distinction crab has not made.** `SessionGrant` is a *local* capability: it says
what this process permits. The web has no idea it exists. When crab's agent adds to a
cart or books a table, the site sees the person's own cookies and cannot tell a delegated
agent from the person — which is precisely why sites are deploying the bot-detection
that browse spent a whole module (`challenge-detection.ts`) learning to classify.

Three consequences worth thinking about now:

1. **The hand-off for a payment is not just a click.** Every protocol above centres on a
   scoped, expiring mandate signed by the person, carrying what was authorised
   (merchant, amount, cart hash) and who may redeem it. If crab's P0 hand-off ships as a
   bare "I clicked Continue", it will be the wrong shape for the one task class where
   hand-off matters most. The card that shows the *origin* should show the *terms*.
2. **Legitimate agents will need to identify themselves.** Web Bot Auth exists because
   user-agent strings are spoofable. A browser that carries an agent is the natural place
   to hold the signing key — and the natural place for the person to see "this site can
   tell this is my agent".
3. **`request_permission` is a local version of Cross App Access.** Token exchange does
   the same thing across an organisational boundary, with the consent recorded at the
   identity provider rather than in the app.

**What to do.** Not build AP2. Do two cheap things: (a) design the hand-off result so it
can carry a *scope* (what was authorised, until when) rather than a boolean, because
retrofitting a scope into a confirmation that returned `true` is a breaking change to
every caller; (b) write down, in `AGENT-SURFACE.md`, that crab's grants are local and
invisible to the network, so nobody later mistakes `act:page` for a delegation a merchant
could verify.

---

## 4. Protocol currency, and the skill that drifts

**The defect.** `Sources/AgentSurface/MCPServer.swift:64`:

> `public static let protocolVersion = "2024-11-05"`

reported rather than negotiated, with a stated and defensible rationale ("an honest
mismatch instead of a handshake that succeeds and then breaks"). The cost is concrete:
MCP `2025-06-18` added **elicitation**, `outputSchema`, structured tool output, resource
links and tool annotations; `2025-11-25` refined them. A client that reads crab's
`protocolVersion` and honours it will not offer elicitation, and crab will never be asked
a question it could have answered natively. browse's tests negotiate `2025-11-25` **and**
`2026-07-28` (`cli/test/mcp-protocol.test.ts`) — the comparable project is two revisions
ahead.

**The irony.** crab rebuilds elicitation by hand: `ask_user`, `request_permission`, and
the whole `get_person_turns` / `answer_turn` / `pt_*` notification wire. That wire is
better than elicitation in one way — it is durable, addressable and survives a disconnect
— and worse in two: no other MCP client can ask a crab user anything, and the person
only ever hears from crab through crab's own UI. Both can be true: speak elicitation where
the client offers it, keep the durable turn queue as the fallback that also serves
notifications.

**The distribution lesson.** Chrome DevTools MCP ships **seven skills** as its documented
onboarding surface and warns, in its README: "Skills describe the tools of a specific
version. Update the skills each time you update the MCP server or the CLI. **Outdated
skills can tell your agent to use tools or parameters that changed.**" browse versions
its doctrine as one file, `cli/skills/browse/SKILL.md`, and its first instruction to the
agent is a *loop* ("inspect, act, verify") rather than a tool list.

crab's doctrine currently lives in the `initialize` `instructions` string
(`MCPServer.swift:182`) — one long run-on paragraph that has grown by accretion to cover
cooperation, page sessions, turn selection, work review, and purchases. It is
unversioned, unreadable as a document, and pinned by no test. WS-N already plans a skill;
this is the reason to move doctrine out of the handshake: **a skill can be versioned
against the catalogue and diffed; a handshake string cannot.**

**What to do.** (a) Add protocol version negotiation with a downward floor — support
`2025-11-25` and `2024-11-05`, report the highest the client asked for that we implement.
(b) Emit `outputSchema` and `annotations`; both are cheap and both improve tool selection
for every host. (c) Implement elicitation as an *optional* client capability. (d) Move
`instructions` into a skill file, and add a test that fails when a skill mentions a tool
that is not in `ToolCatalog.all` — that is the drift Chrome warns about, made mechanical.

---

## 5. Comparable numbers, and the judge problem

**Who.** Steel runs a live Online-Mind2Web leaderboard. Browser Use publishes 97% on
Online-Mind2Web ("self-reported, graded by our own agentic judge"). TinyFish publishes 81%
with all 300 runs and every one of their 40 failures. Operator is cited at 43%.
Mind2Web 2 introduced **Agent-as-a-Judge** for 130 long-horizon tasks. WebVoyager,
WebArena and VisualWebArena remain the standard suites.

**The critique worth reading before writing a single case.** *"An Illusion of Progress?
Assessing the Current State of Web Agents"* (`arXiv:2504.01382`) builds Online-Mind2Web
(300 tasks, 136 live sites) **and** a judge, WebJudge, precisely because self-graded
results were inflating the field.

**What this changes in `.plan/agent-benchmark.md`.** That plan designs a bespoke corpus
and a judge, which is the right engineering and the wrong measurement: crab would end up
with a number nobody can compare to anything. WebArena already ships self-hosted, frozen,
deterministic environments, which is the one variant that fits crab's "no network flake
in CI" constraint. Online-Mind2Web is live and unsuitable for CI but ideal for a periodic
published run.

**What to do.** Keep the bespoke corpus for *crab-specific* gates (focus never stolen,
hand-off honoured, audit rows present). Add an **adapter layer with two published
targets**: WebArena self-hosted for the blocking job, Online-Mind2Web for a weekly
unattended run with the raw trajectories published. Report three numbers, always: task
success, judge identity, and cost/latency per task. The last one is where a local native
browser can win outright and nobody is currently optimising for it.

---

## 6. Organisational policy as a product surface

**Who.** Edge for Business Agent Mode: per Microsoft's own documentation, an administrator
turns Agent Mode on and **specifies the list of approved sites it may operate on**, the
user can "see visual indicators, pause or stop it at any time, and take over for sensitive
steps like passwords or credit card entry". ChatGPT Atlas ships Agent Mode with admin
controls and an agent activity log. There are now third-party "agentic browser security
guides" comparing Comet, Edge and Atlas on exactly these controls.

**Why crab might care.** Everything crab has is *per session and per person*: a grant the
individual approves, an audit log the individual reads. There is no artefact an
organisation can set, and no way to hand an auditor "these are the sites agents were
allowed to act on this quarter, this is what they did, this is where a person took over".
For an individual browser that is correct. For the deployment context this repo is
actually built in (campaign and consulting work, per `.plan/`), it is a procurement
blocker.

Note that crab is already ahead on the hard half: the agent has **its own profile and
space, verified isolated in both directions** (`HANDOVER.md:36`). Edge and Atlas both
run the agent inside the person's signed-in profile and rely on policy plus detection —
which is why the security guides exist. Crab's containment is architectural where theirs
is procedural.

**What to do.** Decide, not build: is `allowedOrigins` (the browse-derived P1 item) a
*user* setting or a *policy file* an admin can deploy? If the latter, it needs a signed
config, a version, and an export of the audit log in a form an auditor can read without
the app. That is a small amount of engineering that changes the sales story.

---

## 7. Observability: emit the standard spans, not a bespoke journal

**Who.** OpenTelemetry's GenAI semantic conventions now define **agent spans** and
**MCP telemetry** explicitly (`semantic-conventions-genai`, still Development status as of
2026, which is the honest caveat). Every observability vendor has adopted them.

**Why it matters here.** The browse journal (§2.4 of `browse-learnings.md`) is a good
format invented privately. The standard equivalent is an OTel span per tool call with
`gen_ai.*` attributes, which means crab's trajectories land in whatever the customer
already runs instead of requiring a crab-specific reader. Crab's `AuditLog.digest` stays
exactly as it is — it is a tamper-evident index, and no standard replaces it — but the
*readable* record beside it should be OTLP-shaped, not JSONL-shaped.

**What to do.** Fold into the journal ticket: make the export format OTel GenAI spans
(JSON, no daemon, no dependency), with the bespoke JSONL retained as the on-disk form.
One decision, made once, saves a second format later.

---

## 8. Ranked: what to do about any of this

**Filed as:** #5 protocol negotiation · #7 doctrine as a skill · #6 console/network/
performance verbs · #10 person interaction action shape · #13 journal (carrying the OTel
export) · #12 allowlist (carrying the user-vs-policy decision) · #24 published-benchmark
adapter · #25 the provenance non-goal note. Item 9 (screenshot-coordinate as the primary
loop) and item 10 (issuing payment mandates) are refusals, not issues.

**Do now — small, corrective, testable**

1. **Protocol negotiation + `outputSchema` + annotations** (§4). Days, not weeks. The
   `2024-11-05` claim is currently costing every client features crab already implements.
2. **Move `instructions` to a versioned skill, with a catalogue-drift test** (§4). Also
   fixes the 1500-character handshake sentence.
3. **`get_console` / `get_network` / `get_performance`** (§1). The largest *functional*
   gap in the 58-tool surface, and it is read-only.

**Decide now, build later**

4. **Hand-off returns a scope, not a boolean** (§3.1), and the card shows terms. Cheap
   now, breaking later.
5. **The journal's export format is OTel** (§7).
6. **Are origin allowlists a user setting or an admin policy?** (§6).
7. **Adopt a published benchmark behind an adapter** (§5), keeping the bespoke corpus for
   crab-specific gates. WebArena for CI, Online-Mind2Web for the published number.

**Track, do not build**

8. **Value provenance** (§2). Write the rule down in `AGENT-SURFACE.md` as a stated
   non-goal for now ("page-derived values are marked, not constrained"), so nobody
   assumes the capability model covers injection.

**Refuse**

9. Screenshot+coordinate computer-use as a *primary* loop. Crab's typed verbs are the
   differentiator; a coordinate loop would throw away the argument provenance that makes
   §2 even conceivable.
10. Becoming an agent-payment rail. Hold the mandate, do not issue it.

---

## 9. Open questions for the person

1. **Is the console/network layer engine work or surface work?** It rides on the CEF
   bridge that `check-engine-seam.sh` guards. If the engine cannot expose console and
   network without widening that seam, the answer may be "not yet" — that is a real
   reason to sequence it after WS-P, not a reason to skip it.
2. **Does `2024-11-05` get fixed as a one-line bump or properly negotiated?** A plain bump
   breaks the stated contract ("reported rather than negotiated") for any client that
   took the sentence seriously, so it is a real decision, not a typo fix.
3. **Who is the second reader of crab's audit log?** If it is ever a compliance officer
   rather than the person, §6 and §7 become requirements instead of options.
4. **Would a published-benchmark number actually move anyone's decision?** If crab's
   adoption is person-to-person, the bespoke corpus is enough and §5 is vanity. If it is
   ever compared to Comet or Atlas in a procurement document, it is the only number that
   counts. This is a question about who buys crab, not about engineering.

---

## 10. Sources

- Chrome DevTools MCP — `github.com/ChromeDevTools/chrome-devtools-mcp`, README
  (tools, seven skills, skill-versioning warning, `--slim`).
- CaMeL — Debenedetti et al., "Defeating Prompt Injections by Design",
  `arXiv:2503.18813`; Simon Willison's write-up; NeuralTrust, "Ten Months After CaMeL".
- AP2 — `cloud.google.com/blog/.../announcing-agents-to-payments-ap2`,
  `ap2-protocol.org`, PayPal developer blog, CSA analysis (mandates as SD-JWT VCs).
- Web Bot Auth — Cloudflare `developers.cloudflare.com/bots/reference/bot-verification/web-bot-auth`,
  `blog.cloudflare.com/web-bot-auth`, `github.com/cloudflare/web-bot-auth` (RFC 9421).
- Cross App Access — Okta developer docs (AI agent token exchange), Auth0 blog,
  `workos.com/blog/cross-app-access-converged-in-eight-days`.
- Benchmarks — `leaderboard.steel.dev/leaderboards/online-mind2web`,
  Xue et al. "An Illusion of Progress? Assessing the Current State of Web Agents"
  (`arXiv:2504.01382`), `osu-nlp-group.github.io/Mind2Web-2/`,
  `browser-use.com/posts/online-mind2web-benchmark`, `tinyfish.ai/blog/mind2web`.
- MCP — `modelcontextprotocol.io/specification/2025-11-25/client/elicitation`.
- Enterprise controls — `blogs.windows.com/msedgedev/2025/11/18/edge-for-business-...`,
  `explore.microsoft.com/en-us/edge/business/ai-browsing`, `openai.com/business/learn/agent-security-enterprise`,
  and the NHIMG "Agentic Browsers Security Guide: Comet, Edge and Atlas".
- OpenTelemetry — `github.com/open-telemetry/semantic-conventions-genai`
  (agent spans), `opentelemetry.io/blog/2025/ai-agent-observability`.
