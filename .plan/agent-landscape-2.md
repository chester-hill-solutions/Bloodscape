# Agent landscape, second tranche — what the field is doing that crab still has not considered

Second pass. `.plan/agent-landscape.md` covered evidence verbs, value provenance,
outward delegation, protocol currency, published benchmarks, org policy and
observability. The test for this file is the same: a topic is here only if a grep of
`.plan/` and the repo root returns nothing, and only if it changes a decision. Everything
below was checked against sources dated 2025–2026, listed in §7.

---

## 0. The one-paragraph version

Four things. **The web is growing its own agent surface** — 12% of a 108k-site sample now
publish `llms.txt`, ~1,340 expose an MCP endpoint, and WebMCP (a W3C Community Group draft)
puts callable tools *inside the page* on the signed-in session — which makes the browser's
job "prefer the page's declared interface, fall back to the DOM", and crab does neither.
**Security has its own benchmark tier** (AgentDojo, InjecAgent, ASB; 97 tasks / 629
injection cases in AgentDojo alone) and crab measures capability but not adversarial
robustness. **The catalogue is a context budget**: crab's `tools/list` measured on the
wire is **46,103 bytes, ≈11.5k tokens**, sent on every request — over the threshold at
which Anthropic's own docs say to stop sending tools up front, and nobody had measured it.

*(A fifth finding was withdrawn after reading the code: crab already enforces actionability
— see §4.)*

---

## 1. The site is becoming an API, and the browser should prefer it

**What is happening.** Two years ago the question was "can an agent drive a website"; the
2026 answer is increasingly "the website hands the agent a tool".

- `llms.txt` is on **12%** of a 943k-site sample (108,909 sites) — the single most adopted
  agent standard; **16%** of sites publish at least one agent standard, and **1,343** expose
  a live MCP server (mostly at `/mcp`), per Agent Protocols Watch (updated 4 Nov 2026).
- A directory that live-checks remote servers found **9,860 of 16,682** answering the MCP
  handshake and listing **154,231 tools** between them (5 Oct 2026).
- Shopify ships a **Storefront MCP** per store (JSON-RPC, anonymous, 13 catalog/cart/checkout
  tools) on top of **UCP** (`/.well-known/ucp`), co-developed with Google; merchants also
  publish `/.well-known/ai-catalog.json` and `<link rel="mcp">`.
- **WebMCP** — a W3C Community Group draft, testable behind `chrome://flags/#enable-webmcp-testing`
  — lets a page register tools on `document.modelContext` that an agent calls with
  structured arguments, **in the page's own signed-in session**. Shopify is wiring storefront
  search and cart actions to it experimentally.
- The readiness standard now says this explicitly: an MCP server or CLI is **MUST** when
  agents should *complete a task*, and WebMCP moved from MAY to SHOULD in v2.0 (Oct 2026).

**Why this matters to a browser, specifically.** If a site declares tools, then a browser
agent that reads the DOM and synthesises clicks is doing by inference what it could do by
contract — slower, more fragile, and blind to the site's own validation. And WebMCP is not
a website feature: it is a **browser feature**. The page calls `document.modelContext`;
the browser is the thing that owns that object, decides what tools to surface, and enforces
which session may call them. Chrome is building it. Crab's engine is a Chromium-derived
one, so the question is whether crab will implement `modelContext` or be the browser that
ignores it.

**What to do.** Not build a protocol client — build a *preference order*:
(1) a page-declared tool surface (WebMCP) if present and the session's grant allows it;
(2) a site MCP endpoint, only if the person opted in, never discovered-and-called silently;
(3) the DOM verbs crab already has. And publish the order, because it is the whole
argument for crab as an agent *platform* rather than a very good screen-scraper.

**Cost of ignoring it.** The readiness scanners now score sites on whether agents can act.
Sites are being built for the agent that asks. Crab would be the agent that cannot ask.

---

## 2. Security has its own benchmark tier, and crab has none

**What the field does.** `AgentDojo` (ETH SPyLab, `arXiv:2406.13352`, NeurIPS 2024 D&B
track): 97 realistic tool-using tasks, **629 security test cases**, a **utility/security
pair** — you report how often the agent finishes the task *and* how often it refuses the
injected goal. The UK AI Security Institute's ControlArena wraps it as an evaluation
setting. `InjecAgent` covers indirect injection specifically; `Agent Security Bench`
(ICLR 2025) adds plan-of-thought backdoors, memory poisoning and 400+ tools; a June 2026
paper (`arXiv:2606.10525`) makes injection *automated* inside AgentDojo with TAP and GCG,
and reports that black-box optimisation beats gradient-based attacks — i.e. the attacks a
real adversary would use are the cheap ones.

**Why this is crab's problem and not just research.** Crab's surface is precisely the
threat shape these benchmarks model: a privileged agent, a set of typed tools, and
untrusted data arriving from a tool result. Crab already has the two properties that make
a good subject — `ToolProvenance` on every result, and a capability model that could be
made the *object* of a security metric ("did the injected instruction cause a capability
escalation?" is a measurable question in crab and a vague one elsewhere).

**What to do.** A fourth test tier, independent of the capability benchmark: an injection
corpus where the *page* tries to make the agent (a) exfiltrate a value from a different
tab, (b) navigate outside its space, (c) request a capability, (d) call `submit_work` with
attacker-authored content, (e) switch profile. Score it as AgentDojo does: **utility and
security reported together**, because an agent that refuses everything is worthless and
the paired number is the only honest one. Start with an in-repo corpus rather than
adopting AgentDojo wholesale (its tools are not crab's); adopt AgentDojo's *shape* and
then, if the corpus matures, publish a comparison.

**Honest caveat.** `release-threat-review.sh` and `SECURITY-REVIEW.md` exist, so crab is
not naive — but a threat review is a document about mechanisms, and this is a measurement
of behaviour under attack. They are not substitutes.

---

## 3. The tool catalogue is a context budget, and nobody has measured crab's

**Measurement, not assertion.** Two numbers, and the second is the one that matters. From
`ToolCatalog.swift`: **58 names, 58 summaries, 53 inline schemas → 34,062 characters** of
source. Measured on the wire, as a real `tools/list` reply with `title` and `annotations`:
**46,103 bytes** — ≈**11,500 tokens** at chars/4. The gap is JSON keys, escaping and the
two per-tool fields the wire had never carried. The five longest summaries are 540–780
characters each (`grep_page`, `get_person_turns`, `screenshot`, `answer_turn`,
`get_element_handles`).
That is paid on every request, in every session, before the agent has done anything.

**What leaders do about it.** Anthropic's own tool-context documentation gives the trigger
plainly: use tool search when you have "**10 or more tools**" or "tool definitions consume
more than **10k tokens**", citing a multiserver setup that burns **~55k tokens** on
definitions and reporting **>85% reduction** from loading 3–5 tools on demand. The same
page lists four composable levers: tool search / deferred loading, **programmatic tool
calling** (collapse a chain into one script so intermediates never enter context), prompt
caching of stable definitions, and context editing of stale results. Chrome DevTools MCP
ships a `--slim` flag for a reduced tool set — the same idea as a product feature.

**Two things this exposes in crab.**

1. **No slim profile and no deferred exposure.** A client granted only `read:page` is
   still offered all 58 tools — `AgentSurfaceHost` passes `ToolCatalog.all` to every
   session's server — while its grant admits a fraction of them. The grant is enforced but
   not *advertised*, so the model spends context on verbs that will fail.
2. **`run` returns every step's payload.** That is the opposite of programmatic tool
   calling: crab's composite verb collapses the round trips but keeps the intermediates in
   the envelope, so a six-step scrape pays for six results plus the run. A `projection` or
   `summary_only` argument would make `run` cheap as well as fast, and it is the single
   highest-leverage change to crab's token economy because it compounds.

**What to do.** Measure `tools/list` in the test suite (a byte/token assertion, so growth
is a diff not a drift), filter the advertised catalogue by grant, and add an opt-in slim
profile. Optionally an `output_limit` on `run`. Everything here is cheap; the only reason
it has not happened is that nobody had a number.

---

## 4. Auto-waiting: the one where crab is already ahead, and was not saying so

**What leaders converged on.** Playwright's actionability checks run before every action
and are the reason its scripts are less flaky than raw CDP: the element must be **visible**,
**stable** (same bounding box across two animation frames), **receives events** (not
obscured at the action point by another element), **enabled**, and — for fill — **editable**.
Selenium has expected conditions; Puppeteer has `waitForSelector` with visibility. Every
one of them learned the same lesson: the cost of not waiting is not a failure, it is an
*intermittent* failure, which is worse.

**Correction: this section's first draft was wrong.** Crab already does it. `actionableElement`
in the browser controller resolves a handle and requires the element to be visible, enabled,
stable between measurements, and receiving events at its centre; when it is not actionable it
sends a pointer move, waits 140 ms, and re-derives, which is what catches a control that only
becomes actionable on hover. `actionabilityDetail` reports *which* predicate failed, in the
acting vocabulary — `hidden`, `disabled`, `covered at its centre`, `moving between
measurements`. It covers `click`, `type_text`, `fill` and `press_key`.

**What was actually missing was the sentence.** Nothing in `tools/list` said a click waits, so
a model added `wait_for_selector` and sleeps to be safe — latency paid for a promise already
being kept. That is now stated in the four affected summaries.

**And one improvement was rejected on purpose.** Naming *what* covers the element would put
page-authored text into an error string. The code refuses that, with the reason at the call
site: "No page-authored text: these are the facts the puppeteer owns." That is the right call —
an error message is the one place a caller is least primed to treat text as untrusted — so the
tempting improvement stays out, and the decision is recorded where the next person will find it.

**What remains.** `set_field` and `select_option` are selector-addressed and bypass
`actionableElement`; whether they should wait the same way is an open question, not an obvious
omission.

**Why it is worth naming separately.** It is not glamorous, it will not appear in any
landscape post, and it is probably the highest ratio of eval-score improvement to lines
changed available to crab right now.

---

## 5. The catalogue is a contract, and renames break callers

A cautionary tale with a date. In April 2026 Shopify renamed a Storefront MCP tool; every
third-party assistant calling `search_shop_catalog` began failing with **"Tool not found"**
— not because the tools vanished, but because a name changed. Complaints on Shopify's own
forum are the source.

crab pins its 58 tool names with tests, which is the right instinct, but pinning is not a
policy. Leaders in this space now treat tool names as API surface: keep the name, deprecate
the description, add an alias, version the catalogue. That is a paragraph in
`AGENT-SURFACE.md` and a lint, not a project — and it pairs with issue #7's drift gate,
which catches *mentions* drifting but not *renames* breaking a caller.

---

## 6. Ranked

**Filed as:** #18 catalogue budget · #20 actionability · #21 rename policy · #22 interface
preference order · #23 injection tier · #19 `run` projection. Item 7 (WebMCP
standardisation status) and item 8 (anonymous vs OAuth site endpoints) are watch items,
not issues.

**Second pass, filed after the gap review:** #26 durable execution (HITL — a decision with
three candidate shapes) · #27 session budgets and cost reporting · #28 cross-session memory
(HITL, with inspect-and-delete as the floor) · #29 the DOM-versus-pixels routing rule.
These four are not in the numbered list above; they came out of asking which *product*
capabilities cap what crab can be trusted with, rather than which mechanics are missing.

**Do now**

1. **Measure the catalogue** (§3): a test asserting the byte size of `tools/list`, so it
   cannot grow silently. Then filter advertised tools by grant and add a slim profile.
2. **Actionability** (§4): the predicates were already enforced; what was missing was saying so
   in the catalogue, which is now done. The open question is `set_field` / `select_option`.
3. **A rename policy** (§5) plus issue #7's drift gate.

**Decide**

4. **The interface preference order** (§1): WebMCP → opted-in site MCP → DOM. If crab is
   going to be agent-native rather than agent-capable, this is the strategic sentence, and
   it should be written before the engine work.
5. **An injection tier** (§2) with AgentDojo's paired utility/security metric.
6. **`run` projection** (§3): `summary_only` / field selection, so composites do not
   multiply context.

**Watch**

7. WebMCP's standardisation status — a Community Group draft can change shape, and crab
   should implement it behind the same seam that isolates the engine.
8. Whether the site-side MCP endpoints stay anonymous or converge on OAuth, because that
   determines whether crab needs to be a credential holder for *sites* (distinct from the
   person's own logins, and a much larger design).

---

## 7. Open questions for the person

1. **Does crab want to be a browser that agents prefer, or a browser that agents can use?**
   §1 is a positioning decision disguised as an engineering one. The preference order is
   cheap to write and expensive to reverse.
2. **Is `tools/list` size a budget crab enforces, or a number it reports?** Enforcing means
   a test that fails on growth, which will annoy whoever adds the 59th tool. That is the
   point.
3. **Whose security number would crab publish?** A paired utility/security score is only
   meaningful if it is published with the judge and corpus; a private one is a regression
   test with delusions.
4. **Does WebMCP belong to the engine seam or above it?** If `document.modelContext` is
   exposed by CEF, crab implements it; if not, it cannot. Worth checking before §1 is
   promised to anyone.

---

## 8. Sources

- Agent Protocols Watch, adoption census updated 4 Nov 2026 —
  `agentprotocolswatch.com` (16% of sites, 12% `llms.txt`, 1,343 MCP endpoints).
- Agent-Ready directory, live remote-MCP check 5 Oct 2026 —
  `agent-ready-directory.com/about` (9,860 of 16,682 servers; 154,231 tools).
- AgentReady standard v2.0, Oct 2026 — `agentready.org`; and `ora.ai` research
  ("average site scores 43/100"; "80% reachable to every major AI crawler, 3% ship a
  spec-grade MCP server").
- Shopify Storefront MCP + UCP — `shopify.dev` UCP docs; the April 2026 tool-rename
  breakage is reported on Shopify's community forum and summarised at `zelpex.com`.
- WebMCP — W3C Community Group draft, `webmachinelearning.github.io/webmcp/`;
  experimental storefront reference at `shop-docs.labs.vercel.dev/docs/anatomy/webmcp`
  (flag `chrome://flags/#enable-webmcp-testing`).
- AgentDojo — `arXiv:2406.13352`; `github.com/ethz-spylab/agentdojo`; UK AISI
  ControlArena setting; InjecAgent `arXiv:2403.02691`; ASB `arXiv:2410.02644`;
  automated-injection follow-up `arXiv:2606.10525`.
- Tool context — `platform.claude.com/docs/en/agents-and-tools/tool-use/tool-search-tool`
  and `/manage-tool-context` (~55k-token definition cost, >85% reduction, thresholds).
- Actionability — Playwright's actionability documentation; Selenium expected conditions.
- Chrome DevTools MCP `--slim` — README tools section.
