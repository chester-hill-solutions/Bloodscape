# Kitesurf — assessment and the two things worth taking

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Research and KIT acceptance reference. The canonical plan owns ordering and open policy decisions; KIT-01 and KIT-02 remain pending.

**Researched:** 2026-11-14.\
**Status:** two slices queued (`KIT-01`, `KIT-02`); everything else considered and rejected here rather
than left implied. No dependency, account, deployment, benchmark or runtime comparison is claimed, and
nothing here authorises work ahead of the [basic-browser validation gate](basic-browser-validation.md)
or the release/security P0 items in [MASTER-PLAN.md](../MASTER-PLAN.md).

**Sources:** Cloudflare changelog [2026-11-12](https://developers.cloudflare.com/changelog/post/2026-11-12-kitesurf-open-source/),
[Browser Run / Kitesurf docs](https://developers.cloudflare.com/browser-run/kitesurf/), the
[introduction](https://blog.cloudflare.com/kitesurf/) and [update](https://blog.cloudflare.com/kitesurf-update/)
posts, and [github.com/cloudflare/kitesurf](https://github.com/cloudflare/kitesurf) at `main`
(Apache 2.0). Claims about its internals below come from that source tree, not from the marketing pages.

---

## 1. What it is, in the facts that bear on our decision

A browser engine in Rust compiled to WebAssembly, running entirely on Cloudflare Workers. No Chromium,
no container, no headless Chrome process: Blitz for HTML/DOM/layout/paint, Stylo for CSS, V8 isolates
for page scripts with Boa for `eval`, Vello/Parley for pixels, Krilla for PDF. One Dynamic Worker
isolate per page or OOPIF. It speaks a **subset of CDP**, so Puppeteer, Playwright, DevTools and
`chrome-devtools-mcp` drive it unchanged.

| Measured (their corpus, warm-pool Chromium) | Kitesurf | Chromium | Relative |
|---|---|---|---|
| CPU, screenshot / HTML extraction | 380 / 229 ms | 1,173 / 877 ms | 3.1× / 3.8× less |
| Memory, screenshot / HTML extraction | 57.8 / 39.4 MiB | 271.0 / 273.7 MiB | 4.7× / 7.0× less |
| Wall time, screenshot / HTML extraction | 1,148 / 820 ms | 637 / 472 ms | 1.8× / 1.7× slower |

730,000+ passing WPT subtests as of their September update; DOM 97%, HTML 96%, selection 99%, SVG 97%,
CORS/XHR 95%. Their own limits list is the important part: **no persistent authenticated session, no
bot-challenge handshake with real TLS fingerprints, no video, no WebGL, no pixel-perfect rendering** —
and those first two are what a browser holding someone's real logins exists for. Beta, free under
per-account limits, under heavy development. Self-hosting needs the Workers Paid plan and, in their
words, Cloudflare Access in front *immediately*, because it has no authentication of its own.

None of that is a criticism. It is a different product for a different threat model: every page
untrusted, every session disposable.

---

## 2. What it proves, which is worth more than the code

1. **Our engine seam was the right call.** A new engine appeared mid-project, from a vendor with a
   distribution channel, and the correct response is this document rather than a migration. The seam
   did its job.
2. **CDP is the interoperability layer, not the product.** Speaking CDP makes Kitesurf usable by every
   automation client on day one — and immediately token-expensive for agents. `chrome-devtools-mcp` is
   measured at 135k response tokens on a navigate (`evals/BENCHMARKS.md`). A bespoke, budgeted surface
   is still the reason an agent prefers us, and nothing here changes that.
3. **A browser built for agents is being built by someone else, and it is not ours.** Their bet is that
   most agent work is public, read-only and bursty. Ours is that the valuable work is the logged-in
   half. Both can be true; neither needs the other's code.
4. **Byte budgets and honest absence are not premature.** The cheapest browser in the world still spends
   the agent's context. The constraint is the conversation, not the CPU.

---

## 3. What we take

Two slices. Both are small, both reuse seams that already exist, and neither adds a dependency.

### KIT-01 — Agent-observable parity harness (P1, S, runs during the gate)

**Goal.** Answer "does the Rune candidate behave the same *for the client*?" the way `ARD-03a` answers
it for the person.

**Why this, and why now.** The 75-case gate measures a human's experience of a window. The migration
risk nobody is measuring is agent-observable drift: a handle label that changes, a text read that gains
a byte, a screenshot that shifts. `.plan/rune-ui-migration.md:391` already warns that "a Rune PNG is not
a Chromium rendering test" — which is exactly why the comparison must be *our two builds*, not us
against Chromium. Cloudflare built the same harness for the same reason: same steps, two engines,
compare the assertions **and** the rendered output at every step. `LD-1` permits it because it is
measurement support for `REL-04`, exactly as `ARD-03a` is.

**Surface and files.** No `Sources/` change.

| File | Change |
|---|---|
| `evals/parity.py` (new) | Entry point, mirroring `evals/run.py`: stdlib only, exit `0` identical / `1` a field differs / `2` could not measure |
| `evals/crab_eval/compare.py` (new) | Normalisation and field-level diff; pure functions, unit-tested without launching an app |
| `evals/crab_eval/app.py`, `mcp.py` | Reused as-is: `launch()` twice with distinct disposable `CRAB_SUPPORT_DIR`s |
| `evals/cases/parity/` (new) | One scripted recipe in the existing `define_case` shape |
| `evals/ledger.md`, `evals/README.md` | The recipe, its evidence artifact and when to run it |

**Method.** One scripted recipe, no model, run against each bundle in turn: `open_tab` →
`wait_for_navigation` → `get_page_text` (fixed limit) → `get_distilled_dom` → `get_dom_outline` →
`get_element_handles` → `grep_page` → `get_field`/`set_field` round-trip → `read_table` →
`screenshot` (fixed `max_pixel_size`, `output=file`). Record each raw result, then normalise:
opaque ids (`ws_`, `sp_`, `si_`, `tb_`, `pf_`, handle ids), nonces, timestamps, durations and absolute
paths are replaced with placeholders; **ordering, counts, roles, labels, text and geometry are kept**.

**Acceptance.**

1. Every tool's result is compared field by field and a difference is reported as
   `{tool, json-path, baseline, candidate}` — never an aggregate score.
2. A tool that did not run, or a bundle that did not launch, exits `2` and is recorded `unmeasured`;
   it is never reported as parity.
3. Screenshots compare pixel dimensions and a perceptual hash with a fixed tolerance, and the report
   labels the comparison "our two builds", not "Chromium fidelity".
4. Timings are reported beside the diff, never folded into pass/fail; there is no timing threshold
   until a baseline exists (the same discipline as `ARD-03a`).
5. **The comparator is proven to fail:** altering one recorded result (a label, an element count, a
   screenshot) makes `evals/parity.py` exit `1` naming that field. A gate that has never failed is a
   gate that has never been tested.
6. Stays manual like every other eval — never added to `./scripts/check.sh`.

**Stop conditions.** No model driver, no LLM judge, no scoring, no WPT, no third engine, no new
dependency, no change to the 75-case ledger. If the recipe needs a tool the candidate does not have,
that is a finding to report, not a reason to weaken the recipe.

**Evidence.** `evals/runs/<id>/parity.json` plus a ledger row naming both build identities.

---

### KIT-02 — Agent-authority destination guard (P1, S, release gate with WS-F)

**Goal.** An agent can be talked into pointing a tab at the person's router, a NAS admin page, a
sidecar, or a cloud metadata endpoint, and then read it with `get_page_text`. Today the boundary
refuses *schemes* it cannot serve (`PolicyEngine.supportsNavigation`) and the ad/tracker filter
deliberately never blocks IP literals or loopback (`FilterList.isNeverBlockable` — correct for the
person, who owns the LAN). Nothing classifies **where** an agent-navigated tab is pointed.

**Why this is ours to fix, not Kitesurf's.** Cloudflare puts every page in a disposable isolate with no
network identity, so the LAN is not reachable from its engine at all. We cannot copy that property — a
local browser is *on* the LAN by definition. We can copy the principle: **one destination decision, made
before the request, applied to every path an agent can reach.** The page content that comes back is the
exfiltration risk (it goes to the model provider), not the packet.

**Surface and files.**

| File | Change |
|---|---|
| `Sources/BaseKit/PrivateNetworkDestination.swift` (new) | Pure classifier: `URL` → `.publicWeb`, `.privateNetwork`, `.nonWeb`; table-tested, no I/O, no DNS |
| `Sources/AgentSurface/PolicyEngine.swift` | A private destination on `navigate`/`open_tab` resolves to its own capability, the same way `file:` resolves to `navigate:file` |
| `Sources/AgentSurface/SessionGrant.swift` | New `case navigatePrivate = "navigate:private-network"`, absent from `readOnly`, added to `verbsNeedingConfirmation` |
| `Sources/Features/BrowserController.swift` | `engineTab(_:decideNavigation:)` (~:4162) refuses a private destination when the tab's `TabAuthority` is `.agentOwned`/`.lent(…, .agent, …)`; the person's tabs are untouched |
| `Sources/AgentSurface/ToolCatalog.swift` | Capability row for the new verb path; no new tool |
| `AGENT-SURFACE.md` §6/§11, `RELEASE-THREAT-MODEL.md` | Capability table and the threat row — `release-threat-review.sh` fails until both name it, which is the ratchet working |

**Classification (explicit, tested, no guessing).** Refused as `.privateNetwork`: IPv4
`0.0.0.0/8`, `10/8`, `100.64/10`, `127/8`, `169.254/16`, `172.16/12`, `192.168/16`, `224/4`, `240/4`;
IPv6 `::1`, `fc00::/7`, `fe80::/10`, and IPv4-mapped forms; host `localhost` or any `*.localhost`;
single-label hosts (no dot); and the reserved suffixes `.local`, `.internal`, `.home.arpa`, `.lan`.
Plus the encodings a naive check misses: `0x7f000001`, `2130706433`, `127.1`, trailing-dot hosts,
uppercase and percent-encoded hosts, and userinfo (`http://127.0.0.1@evil.com` is `evil.com` and must
**not** be refused). Tests assert what `URL.host()` actually returns for each form; the table is the
specification, not an assumption about Foundation.

**Enforcement, in three places because an agent has three ways to arrive.**

1. **Tool boundary** — `navigate`/`open_tab` to a private destination needs `.navigatePrivate`; the
   refusal names the capability, so the agent can ask instead of guessing.
2. **Engine navigation decision** — a redirect, `window.open`, meta refresh or form submission on an
   agent-owned tab is cancelled at the seam with the URL and reason recorded in the journal/audit.
   This is the path a tool-level check cannot see.
3. **After settle** — if the URL a tab actually settled on classifies private and the session lacks the
   capability, the tab is closed, the result is `destination_refused` with the observed URL, and the
   audit records it. This is the only cheap cover for a *name* that resolved privately.

**Acceptance.**

1. `PrivateNetworkClassifierTests`: ≥40 table rows covering every form above, each asserting the class
   and, for the userinfo case, that a public host is not refused.
2. `PolicyEngineTests`: a read-only grant is denied and the denial **names**
   `navigate:private-network`; holding it permits; `verbsNeedingConfirmation` contains it, so the
   person is asked rather than silently granting LAN reach.
3. A fixture that `302`s to `http://127.0.0.1:<port>/` leaves the fixture's request counter at **zero**
   for the refused hop — the refusal happens before the request, and the test proves it by observation.
4. The person's own tab navigates to the same loopback fixture normally; `FilterList` is not modified
   and its loopback exemption keeps its existing test.
5. Journal/audit entry exists for each of the three enforcement points and carries the URL and reason,
   never page content.
6. Live scratch-bundle run: denied with the capability named; granted plus confirmed, allowed; person
   tab unaffected.

**Honest limits, recorded rather than papered over.** A public hostname that resolves to a private
address is not caught at request time — `decideNavigation` is synchronous and CEF's callback does not
surface the resolved peer, and `CefSwift` exposes no `get_resource_request_handler`, which
`EngineNavigationDecision` already documents. Subresources (`<img src="http://127.0.0.1/…">`) are not
intercepted at all: that is a blind probe by the page, not an agent read, and it stays a named residual
risk. DNS rebinding between decision and connect is in the same residual. Do not claim otherwise in
`AGENT-SURFACE.md`.

**Stop conditions.** Do not touch `FilterList` (the person must keep reaching their own dev servers).
Do not add DNS resolution to a synchronous decision. Do not retrofit subresource filtering into this
slice. Do not change person-initiated navigation.

**Adjacent finding, routed rather than fixed.** `PolicyEngine.supportsNavigation` permits `data:` with
no `executeScript` capability, so `data:text/html,<script>…` is reachable in an agent-owned tab. That is
a separate question with its own trade-offs; it belongs in `SECURITY-REVIEW.md`, not silently folded
into this slice.

---

## 4. What we reject, and why

| Candidate | Why not |
|---|---|
| Kitesurf as a backend, local or remote | No authenticated session, no bot-challenge handling, no video/WebGL, 1.8× slower, beta. It would need an account, a Workers Paid plan and an Access deployment to *start*, and it contradicts locked decisions: local agents only, tier-3 remote deferred indefinitely |
| Porting any of its code | Rust/WASM on Workers does not cross into Swift/CEF. Apache 2.0 permits the copy; the seam forbids the dependency |
| `chrome-devtools-mcp` or CDP as the agent surface | 135k tokens on a navigate where every tool here is budgeted. Our surface is the differentiator |
| A second local engine "just in case" | One engine, one seam, one gate. The seam exists to make CEF reversible, not to run two |
| Scene/screenshot sidecar with node geometry | `get_element_handles`, `element_at_point` and `mutation_gen` already answer the questions it would answer. It adds a persisted artifact containing page geometry for no measured need |
| Scene streaming into agent context | A versioned binary frame protocol is a fine transport and a terrible tool result |
| WPT-style conformance work | CEF supplies conformance; we would be testing Chromium. KIT-01 compares *our* builds, which is the question we have |
| WebMCP discovery/invocation | A real idea, but experimental, Chrome-ecosystem, needs engine support, and it is new feature work behind the gate. Watch, do not queue |
| Fault-injection pass over all 69 tools | The framing is good; the work is ours and already owned by `cef-shutdown-latency`, `quit-reliability` and `reliability-remediation`. Keep the invariant, don't open a fourth reliability stream |
| Loop-metric definitions as their own slice | One paragraph in `ARD-01b` (time-to-first-useful-read, bytes and calls per task), not its own ticket |

## 5. Watch trigger

Revisit Kitesurf — and only then — if one of these becomes true and is written down:

1. A measured need for **parallel public-page reads** that local panes cannot meet (would have to come
   out of `ARD-03a` or a real task, not a hunch).
2. A decision to offer a **remote/third-party fetch** mode. That sends URLs to Cloudflare, changes the
   privacy posture in the UI, and needs an explicit yes — not a side effect of liking their benchmark.
3. CEF's inability to isolate an untrusted origin becomes a **documented blocker** with a reproduction,
   which is the same trigger already recorded for the Chrome-framework investigation.

Until one of those exists, the answer is this document: no dependency, no account, no code.

## 6. Decisions needed

- **D-KIT-1.** Is `navigate:private-network` the right shape — one session-level capability — or should
  LAN reach be per-origin allowlisted (a dev-server list in Settings)? KIT-02 assumes the capability
  and the confirmation; an allowlist would be friendlier and a larger surface.
- **D-KIT-2.** Does the post-settle close (enforcement point 3) belong in this slice, or wait until
  there is a failure that needs it? It is the one part that can surprise a person by closing a tab.

## 7. Verification of this planning update

Read: the changelog, both blog posts, the Browser Run Kitesurf page, and the repository at `main`
(`README.md`, `packages/engine/src/cdp/{accessibility,outbound-filter-registry,scene-stream}.ts`,
`packages/engine/src/rbi-protocol.ts`, `packages/core/src/paint/scene_record.rs`, `AGENTS.md`). Read in
this repo: `MASTER-PLAN.md`, `PIPELINE.md`, `.plan/basic-browser-validation.md`,
`.plan/next-steps-orchestrator.md`, `Sources/AgentSurface/{PolicyEngine,SessionGrant,ToolCatalog}.swift`,
`Sources/BaseKit/FilterList.swift`, `Sources/Features/TabAuthority.swift`,
`Sources/EngineBridge/EngineNavigationDecision.swift`, `evals/` layout. **No code, test, dependency,
account or deployment was changed or run by this planning update;** the two slices are proposals whose
acceptance has not been demonstrated.
