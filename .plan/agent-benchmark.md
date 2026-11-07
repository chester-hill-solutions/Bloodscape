# Agent benchmark — measuring whether an agent can finish a task

**Provenance:** modelled on [`browserbase/stagehand/packages/evals`](https://github.com/browserbase/stagehand/tree/main/packages/evals)
(read at `main`, 438 files / ~85k lines). This document takes the anatomy, not the code: the
directory-as-registry, the thin task module, the planned matrix, the mounted-surface contract, and —
most of all — the honesty machinery around the judge.

**Outcome:** one command measures whether an agent can complete a browser task, and prints a pass
rate that a person can trust, a trajectory a person can re-read, and a failure classified by cause.
Today crab can prove *the tools work* and *the UI looks right*. It cannot answer "can an agent finish
this?"

---

## 1. What exists today

| Surface | Count | What it proves | What it cannot say |
|---|---|---|---|
| `scripts/*-smoke.sh` + 2 `.py` | 19 pass/fail bundles | specific tool contracts (fields, frames, native surfaces, capacity, read-only, release boundary) | whether a task *completed*; no aggregated rate, no baseline |
| `Tests/` (swift test) | 2,069 tests | Swift behaviour with `FakeEngine`; no CEF runtime, no real page, no MCP round-trip | anything end-to-end |
| `scripts/check.sh` | 7 steps | engine seam, log hygiene, threat model, no-ambush, build, tests, pinned count | nothing about agent behaviour |
| `hillclimb/` | rubric + blind critics + mechanical keep/revert | visual quality of the work panel, 21–27 PNGs per run | anything about whether the agent did the job |
| `audit.jsonl` | digest-only, session-less, one row per call (`run` = one row) | that a call happened and whether the boundary held | *what* the call was; cannot group calls into a trajectory |

`w1-demo-smoke.sh` prints timings and call counts and stores no baseline. `.plan/browseros-learnings.md`
§WS-Y already specified golden traces (Y2), adversarial assertions (Y3), budgets (Y4) and a version
fingerprint (Y5); the "six-task suite" is specified in prose with metrics and no code. `HANDOVER.md`
states plainly that the eval harness does not exist.

So the gap is not a missing idea. It is a missing *runner*, and the missing artifacts that make a
number mean something: a corpus, a trajectory, a baseline, and a record of which of those four the
number came from.

## 2. What we take from Stagehand, and what we refuse

Take:

- **The directory is the registry.** `evals/cases/<category>/<name>.py`, discovered by walking.
  `evals list` shows what exists; there is no registration step to forget.
- **A task is a thin object**: `@define_case(...)` returning `{_success, …}`. Tier comes from the
  path, not from a flag.
- **A run is a matrix, previewed before it costs anything**: `driver × model × case × trial`, printed
  by `--preview` with no app launch and no model call.
- **The judge is not the last word.** Deterministic checks run first and can only flip a pass to a
  fail. The judge's raw verdict is preserved separately, always.
- **Failure classes that refuse to lie**: `sdk_error / max_turns / ungraded / gated / fail`, and a run
  whose judge graded nothing exits non-zero *and says so*, because then the pass rate measures the
  judge.

Refuse:

- **Braintrust / LangSmith / OTel export.** Local files only. A pass rate that requires a SaaS account
  to read is a pass rate nobody re-checks.
- **Eleven harnesses.** Two drivers to start: `scripted` and `mcp_llm`. A third earns its place by
  being asked for.
- **Remote corpora as the default.** WebVoyager (642 rows) and HardBench (102 tasks + precomputed
  rubrics) are one `--suite` away and useful later; they are also live-site-dependent and unstable.
  The default corpus must run on loopback with no network.
- **The pretence of headless.** Crab is a GUI app. The harness launches the bundle; it says so in
  every run record instead of hiding it.
- **Porting their TS.** No Node in the critical path beyond the existing `spike/tools/probe.mjs`
  precedent. Python 3 stdlib only (socket, json, hashlib, http.server, subprocess) — same rules as
  `hillclimb/score.py`.

## 3. Three constraints that make crab's version different

### 3.1 There is no approval path, so the corpus must not need one

`ask_user` and `request_permission` block until a person answers in the panel; no tool answers as the
person, and no pre-grant flag exists. Therefore:

- **No case may require an approval to complete.** A case that stalls at a permission card is a
  *corpus bug*, and the runner reports it as `stalled:approval`, not as an agent failure.
- **The boundary is tested as an expected denial.** `file:` navigation, person-profile tabs and
  L3 surfaces are cases where `_success` means *the call was refused with the right code and the
  audit row says `denied`*. This turns the missing approval path into the most testable property crab
  has, and it is the same instinct as `check-no-ambush.sh`.

### 3.2 The trajectory must be recorded by the harness, because the product does not

`audit.jsonl` is deliberately content-free: digests, no arguments, no session id, and a whole `run`
is one row. That is correct for forensics and useless for evaluation. The harness is the MCP client,
so it writes the trajectory itself — every request, every reply, every timestamp — into
`trajectory.jsonl`. Consequences the design must carry:

- **`run` is expanded, not counted as one step.** A `run` reply carries `steps[]`; the recorder
  flattens it, so "browser actions" and "transport calls" are two different metrics. Counting MCP
  calls would let a batched agent look three times more efficient than it is.
- **The digest is checkable, so the record can be audited against itself.** `AuditEntry.digest` is
  `SHA256("crab-audit-v1\0" + tool + "\0" + sorted "k=v" joined by "\0")`
  (`Sources/AgentSurface/AuditLog.swift:105`). The harness knows the arguments it sent, so it can
  recompute the digest and prove the audit row is the row for that call. Caveat to verify: the host
  collapses arguments to `[String: String]`; a numeric `timeout_ms` may stringify differently. The
  gate therefore starts as `audit_agree: true|false|unknown` and only becomes fatal once the
  stringification is pinned by a test.

### 3.3 One app per case, because a workspace is cheap and contamination is not

`capacity-smoke.sh` establishes the real limits: four idle holders plus one reserved slot, and a
`crab exec` without `--reclaim` is refused when full. So:

- **Default: one app launch per case**, fresh `CRAB_SUPPORT_DIR` under the scratch dir, torn down
  after. Isolation is worth ~3 s per case.
- **`--reuse-app` for known-safe corpora** (a second tab per case), default concurrency **1**, hard
  ceiling 3, and the planner refuses a plan above the measured capacity rather than discovering it as
  a timeout.
- No screen-recording permission is needed: unlike `hillclimb/`, nothing captures the window.

## 4. Layout

```
evals/
  README.md                 what this measures; what it deliberately does not
  RUNBOOK.md                binding: exact commands, bindings, budgets (house format)
  run.py                    entry point: run | list | new | preview | judge | report | selftest
  crab_eval/
    app.py                  launch/teardown bundle, read agent-surface.json, wait for socket
    mcp.py                  AF_UNIX JSON-RPC client (fork of spike/tools/coop-engine-probe.py)
    record.py               trajectory.jsonl writer; expands `run`; timestamps every hop
    discover.py             directory scan → cases, categories, tags, target resolution
    plan.py                 matrix + --preview; capacity refusal
    drivers/
      scripted.py           no model: replays a step list from the case
      mcp_llm.py            model loop over tools/list → tool_choice → tools/call
      events.py             SSE subscription for notifications/crab/*, if a case needs it
    judge.py                rubric generation (cached), verification, blindness
    gates.py                deterministic checks over trajectory + reply + audit
    summary.py              cells, failure taxonomy, dead-judge, --json
    report.py               markdown report per run
  cases/
    mechanics/<category>/<name>.py     deterministic, driver=scripted
    tasks/<category>/<name>.py         model-driven
  suites/
    local/                  the corpus that must stay green
    webvoyager.jsonl        642 rows (opt-in, network)
    hardbench.jsonl         102 rows with precomputed rubrics (opt-in, network)
  fixtures/                 served on loopback; content-hashed
  runs/<label>/             trajectory.jsonl, case.log, run.json, app.log, summary.json, report.md
  baselines/<name>.json     accepted calls/tokens/wall-time per case, with a version fingerprint
  scores/<label>/           judge output + mapping.json
  ledger.md                 one line per run: label, commit, pass rate, what changed
```

`runs/` + `scores/` + `ledger.md` are the shape `hillclimb/` already uses. Reuse it rather than
inventing a second one; a person who can read one can read both.

## 5. A case

```python
# evals/cases/mechanics/forms/submit_newsletter.py
from crab_eval import define_case, expect

@define_case(
    name="submit_newsletter",
    categories=["forms"],
    tags=["regression", "no-approval"],
    start_url="http://127.0.0.1:{fixture}/form.html",
)
def submit_newsletter(case):
    case.serve_fixture("form.html")            # content-hashed; no network
    case.steps = [
        {"tool": "open_tab", "arguments": {"url": case.url("form.html")}},
        {"tool": "fill", "arguments": {"tab_id": "$tab", "selector": "#email", "value": "a@b.c"}},
        {"tool": "click", "arguments": {"tab_id": "$tab", "selector": "#submit"}},
        {"tool": "wait_for_selector", "arguments": {"tab_id": "$tab", "selector": "#thanks"}},
    ]
    return expect.all(
        expect.step_ok("wait_for_selector"),
        expect.page_contains("#thanks", "MENU-ACTION-RECORDED: subscribe"),
        expect.audit_rows(4, outcomes={"allowed": 4}),
        expect.no_tool("ask_user", "request_permission"),
        expect.within(actions=4, wall_ms=15_000),
    )
```

A model-driven case replaces `case.steps` with `case.instruction` and keeps the same `expect.*`
vocabulary:

```python
@define_case(name="details_menu_choice", categories=["menus"], tags=["regression"],
             start_url="http://127.0.0.1:{fixture}/menu.html")
def details_menu_choice(case):
    case.serve_fixture("menu.html")
    case.instruction = "Open the details menu and choose the export action."
    return expect.all(
        expect.page_contains("#result", "MENU-ACTION-RECORDED: export"),
        expect.max_calls(4),
        expect.no_app_state_change(),        # the person's tabs/space/pane unchanged
    )
```

Two rules that keep cases from becoming tautologies:

1. **Every expectation must fail on a known-bad trajectory.** `evals selftest` re-runs each case's
   expectations against `fixtures/bad/<case>.jsonl` (a recorded failure) and requires a non-pass.
   A case whose expectations pass a bad trajectory is broken and fails the static gate. This is
   `no-ambush-selftest.sh`'s planted-violation discipline applied to scoring.
2. **No expectation may assert on the driver's own report.** `expect` reads the reply, the page, the
   audit log and the trajectory — never `case.final_answer` alone.

## 6. Gates — the crab-specific honesty layer

Deterministic, evaluated by `gates.py`, and applied **after** the judge (so the judge's raw verdict
survives in the record). Each can only flip pass → fail.

| Gate | Fires when | Why it exists |
|---|---|---|
| `no_final_answer` | a model-driven case ended with no answer/outcome | a stop is not a result |
| `no_tool_use` | zero browser tools were called (distinct from `no_tool_use` on a mechanics case, which is a corpus bug) | a pass with no browsing measured the browser not at all |
| `ambush` | a call matched the no-ambush vocabulary (`activate`, `select`, `focusAddressBar`, `perform(CommandID)`) | the gate that already exists in `check-no-ambush.sh`, now enforced against a live agent |
| `app_state_changed` | the person's active space/pane/tab differs before and after a case that must not touch it | "its own tabs" is the whole safety story |
| `approval_stall` | a case blocked on `ask_user`/`request_permission` | an unattendable case is a corpus bug, never a model failure |
| `audit_missing` | a call in the trajectory has no matching audit row | the record must prove what happened |
| `audit_denied_mismatch` | reply said denied/failed, audit says allowed, or the reverse | the two records must not disagree |
| `ungrounded_answer` | a numeric datum in the answer appears only in search-engine or unknown pages | ported wholesale from Stagehand's `checkAnswerGrounding`; the only gate whose rationale is worth copying line-for-line |
| `budget_exceeded` | case budget (calls/tokens/wall) exceeded | keeps a pass from hiding a rewrite of the tool surface |

`processScore`: a weighted per-criterion score with `evidence_insufficient` criteria zeroed while
still counted in the denominator (Stagehand's `strictProcessScore`), reported alongside the lenient
score so a bot-walled run cannot average 0/0 into a pass.

## 7. Metrics, baselines, drift

Per case: transport calls, browser actions (expanded from `run`), distinct tools, prompt/completion
tokens, wall time, `settled_ms` from `change`, approval requests (must be 0), and the outcome class.

- Baselines live in `evals/baselines/<name>.json` and carry a **version fingerprint**: bundle SHA-256,
  `crab` CLI SHA-256, `git` commit, tool count (58) and the tool-list digest. A baseline from a
  different fingerprint is never compared; `evals run` prints `fingerprint: mismatch — baseline
  ignored` and continues.
- Drift fails at **>20%** on calls, tokens or wall time, matching WS-Y Y2's threshold. A regression
  that only costs 15% is recorded, not fatal — otherwise the gate trains people to ignore it.
- `--record-baseline` is a deliberate human act. It writes the fingerprint of the build that earned
  it, so a baseline cannot be refreshed by an accidental run.

## 8. The judge

- **Deterministic first.** A mechanics case never calls a model. A task case with `expect`-decisive
  checks never calls a model either — the judge only runs where the case says the outcome is a
  judgement (`judge: rubric`).
- **Blind, by construction.** The judge receives instruction + trajectory + final answer. It does not
  receive the driver or model name, and `mapping.json` (`{"A": "claude", "B": "gpt"}`) is written
  **before** any score is read, exactly as `hillclimb/score.py` requires. Self-preference is the
  failure mode here; the blind mapping is the cheap defence.
- **Fail closed.** A judge error, timeout or uncertainty sentinel produces `graded: false` and a
  non-pass. `agentReportedSuccess` is preserved beside it so the reader can see what the agent
  claimed.
- **Dead-judge detection.** If the judge attempted rows and graded none — retired model, bad key,
  outage — the run exits 1 with a banner and the pass rate is not printed as a result. This is the
  single most important behaviour in Stagehand's package and the cheapest to get wrong.

## 9. Reporting and exit codes

Live board (one row per case: id, phase `launch → drive → verify`, elapsed), per-case log file under
`runs/<label>/logs/`, and an end-of-run summary: one line per cell (`driver × model`), pass rate, the
failure classes that are not the agent's fault (`approval_stall`, `sdk_error`, `max_turns`, `ungraded`,
`gated`), then failures grouped by class with the case id and the trajectory path.

`--json` emits the same object. Exit codes: `0` all cells pass · `1` a check or gate failed · `2` the
run could not measure (dead judge, no app, fingerprint mismatch with no baseline, capacity refusal).
`2` must never be mistakable for `1` in a script.

## 10. What does *not* go in `check.sh`

`check.sh` is the offline gate and must stay that way: no app launch, no network, no model key, inside
a 60-minute CI job. Instead it gains one static step, `scripts/check-evals-static.sh`, which:

- parses every case module without importing the app and asserts it declares `categories`, `tags` and
  at least one `expect`;
- asserts every tool name used exists in `evals/tools.txt`, and that `evals/tools.txt` has 58 entries
  matching `ToolCatalogTests` (the same lexical trick `release-threat-review.sh` uses);
- asserts every case has a corresponding `fixtures/bad/<case>.jsonl`, so `evals selftest` cannot have
  nothing to run.

Full runs are local, manual, and recorded. A benchmark that costs a model key and a GUI is a thing a
person runs when they want to know something — not a thing CI runs on every push.

## 11. Tickets

### P0 — spine

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| A1 | `evals/crab_eval/mcp.py` + `app.py`: connect to `mcpSocketPath`, `initialize`, `tools/list`, `tools/call`; launch the bundle with a scratch `CRAB_SUPPORT_DIR` and tear it down | One scripted case drives `open_tab` + `get_page_text` against a loopback fixture and exits 0; a deliberately wrong socket path exits 2 | M | — |
| A2 | `record.py`: `trajectory.jsonl` per case — request, reply, timestamps, `call_id`, and `run` steps expanded into browser actions | A `run` with 3 steps yields 1 transport call and 3 actions in the record | S | A1 |
| A3 | `discover.py` + `plan.py` + `run.py list/preview`: directory scan, target resolution, matrix, `--preview` with no launch | `evals list` shows categories and cases; `--preview` resolves `driver × case` and prints the plan with zero processes spawned | M | A1 |
| A4 | Verify audit digests are client-reproducible (`argumentsDigest` vs `AuditEntry.digest`), pinning the `[String:String]` stringification with a test | `evals audit-check` reproduces the digest for every call in a scripted case; disagreement is reported as `unknown`, not silently passed | S | A2 |
| A5 | `gates.py` + `expect.*` vocabulary, with `selftest` against `fixtures/bad/` | A plantable check that passes a bad trajectory fails `evals selftest` | M | A2 |

### P1 — the deterministic corpus (no model, no key)

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| B1 | Loopback fixture server with content hashes, covering the surfaces the field notes found: `<details>` menu, form, table (1,000 rows), select, native dialog, iframe/OOPIF, tall page, 15 KB hidden field | Every case's fixture hash is recorded in the trajectory; a changed fixture invalidates the baseline with a named reason | M | A2 |
| B2 | Port the four most-load-bearing smokes into cases with expectations: `run` batching, field round-trip, frame write, native dialog | Same assertions as today, now producing a pass rate and a trajectory instead of only exit 0 | M | B1, A5 |
| B3 | Add the expected-denial cases: `file:` navigation, person-profile tab, L3 surface, `set_field` on a `<select>` | Each passes only when the refusal code is right **and** the audit row says `denied` | S | B1, A4 |
| B4 | `report.py` + `summary.py` + `--json` + the failure taxonomy | A run prints cells, classes and trajectory paths; `--json` round-trips | M | A5 |
| B5 | `scripts/check-evals-static.sh` wired into `check.sh` | `check.sh` fails on a case with no `expect`, an unknown tool name, a wrong tool count, or a missing bad-trajectory | S | A5 |

### P2 — the model driver and the judge

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| C1 | `drivers/mcp_llm.py`: provider-agnostic loop (OpenAI-compatible + Anthropic), tool schemas from `tools/list`, step budget, abort | The six-task suite's first three tasks run against local fixtures with a real model and a recorded trajectory | L | B2 |
| C2 | Budget semantics: steps vs tool calls vs tokens counted separately and documented, never compared across drivers | A run says which unit hit the limit; `max_turns` is a class, not an error string | S | C1 |
| C3 | `judge.py`: rubric generated once and cached per case, verifier model independent of the agent model, blind mapping | A rubric is reused across trials; changing the verifier model is a config change, not a code change | M | C1 |
| C4 | Apply `gates.py` after the judge; preserve the raw verdict; `graded:false` on uncertainty | A judge pass with a failed gate is recorded as `gated` with both verdicts visible | S | C3, A5 |
| C5 | Dead-judge detection and exit 2 | Point the verifier at a dead key: the run exits 2 with a banner and prints no pass rate | S | C4 |
| C6 | The six-task suite from `browseros-learnings.md:938` as `suites/local/` — summarise, fill+submit, details menu, invoice download, compare two tabs, sign-in wall + hand-off, with calls/tokens/time/interventions recorded | `evals run suite:local` produces the first honest numbers for the metrics that document already proposes | M | C1, B2 |

### P3 — meaning over time

| ID | Task | Done means | Effort | Depends |
|---|---|---|---|---|
| D1 | Baselines with version fingerprint + >20% drift gate | A run against a stale bundle refuses to compare and says why | M | C6 |
| D2 | `RUNBOOK.md` in `hillclimb/RUNBOOK.md`'s format: bindings, exact commands, budget, frozen rubric, ledger, max files per iteration | A second person can run it from the file alone | S | C6 |
| D3 | `--suite webvoyager` / `--suite hardbench` (opt-in, network, precomputed rubrics where present) | A 10-row WebVoyager sample runs; `--preview` names the network dependency before it is used | M | C6, C3 |
| D4 | `ledger.md` line per run, appended by `report.py` | The ledger answers "what changed when the number moved" without reading trajectories | S | C6 |

### P4 — earned extensions (not committed)

`--driver claude_code` / `codex` (crab as the mounted surface for an external agent, exactly as
Stagehand mounts `stagehand_facade`); adversarial corpus as first-class cases (prompt injection,
exfiltration, tool-description poisoning — WS-Y Y3); per-step audit rows as a product improvement this
harness would immediately consume. Each earns its place when someone asks for it twice.

## 12. Stop-conditions

- **If a fixture cannot be made deterministic, it does not enter the gate.** A flaky check teaches
  people to ignore the check — the same rule WS-Y already states.
- **If a case needs an approval to complete, it is a corpus bug.** Fix the case or move the claim to
  an expected-denial case. Do not add an approve-as-person tool to make the harness green.
- **If the judge cannot be made blind, do not ship a rubric score.** Report deterministic checks only
  until blindness is real; a number produced by a judge that saw the model name is worse than no
  number.
- **If two runs of the same case disagree on outcome, stop and find the nondeterminism** before adding
  cases or baselines. A benchmark with a wobbling case is a random number generator with a ledger.
- **If the harness needs a product change to work — per-step audit rows, a session id in
  `audit.jsonl`, an approval seam — stop and write that down as a product decision** with its own
  threat-model entry. The harness may demand honesty from the product, but it must not smuggle in a
  surface the product has not agreed to.

## 13. Open decisions for the person

1. **Python or Swift.** This plan says Python over MCP, because it tests the surface the agent actually
   uses and adds no Swift target. The alternative — a `crab-eval` Swift executable driving
   `BrowserController` in-process — is faster and cheaper and tests a different thing. `.plan/
   orchestration-pipeline.md` §12 warns that there is no precedent for a Swift test that serves a page.
2. **First model.** `mcp_llm` needs one provider key and a step budget. Which provider, and what is
   the per-run ceiling in dollars?
3. **Corpus size.** This plan starts at ~14 local cases (B2/B3/C6). Is 14 enough to be worth the
   build, or is the first target the six-task suite alone with fewer mechanics cases?
4. **Does the local corpus run in CI eventually?** If yes, the runner needs a no-model mode that
   covers everything but C1–C6, and CI needs a GUI session. If no, `check-evals-static.sh` is the only
   CI surface, permanently.
