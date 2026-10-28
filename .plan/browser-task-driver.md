# The cheap tier: a bounded task driver

Inspired by [`jkudish/jev-browser`](https://github.com/jkudish/jev-browser). That project's idea is not
its browser — it is its **loop**: one Choice over a bounded element list, two Nouls (goal, stuck), and
code-owned budgets. The model never writes prose and never owns control flow.

CrabScape already has what jev-browser has to fake — the person's real session, and the action verbs —
but every agent action came from an external MCP client deciding what to do next. This adds the third
tier.

| Tier | Who decides | Cost | Job |
|---|---|---|---|
| Person | you | — | browsing |
| **Task driver** | Jev + code gates | ~$0.002 | "find the price", "fill this form", "open the docs" |
| External agent (MCP) | frontier model | cents+ | open-ended research, drafting |

## What is built

- `Sources/BaseKit/BrowserTask.swift` — observation, actions, Jev wire types, the loop and its gates.
- `Sources/BaseKit/JevCredentials.swift` — carrier resolution (OpenCode, OpenRouter, TypeSafe).
- `Sources/BaseKit/JevHTTPTransport.swift` — the live call, one request per step.
- `Sources/Features/BrowserTaskPage.swift` — the adapter over the **existing** agent page verbs, plus
  `BrowserController.runBrowserTask`.
- `Sources/Features/BrowserTaskTraceView.swift` — the step trace in the work panel.
- The sidebar's Agent section gains "Ask CrabScape to do this" — shown when a tab is shared, because
  starting a run is an act of authority (the same rule as sharing or pausing).
- The work panel's Conversation section shows the **step trace**, pinned above the turns: every step
  names the action in the page's own words, with its confidence and the two gate judgments. Steps are
  published as they execute, so a run can be watched (and paused) while it runs. The sidebar keeps only
  the outcome — it owns the authority to start a run, not the record of it.

## The gates, and why they are in code

Checked before every action, in this order:

1. the model chose `done`;
2. `goal > 0.85`;
3. `stuck > 0.85`;
4. step budget (12);
5. time budget (90 s).

Then, per step:

- **Repeat with no change** — same action against an unchanged page fingerprint → take the next-best
  option above 5% from the Choice distribution; if there is none, stop as `stuck`. Split probability
  across several similar links is the case this exists for.
- **State-changing actions** go through an `approve` hook. The app's current default allows them,
  because the tab is one the person explicitly shared; the hook is where the policy engine will go.
- **No low-confidence override.** Low confidence is not a stop condition: several similar elements are
  usually several acceptable choices, not uncertainty.
- **Pause still works.** Every action goes through the agent verbs, which recheck authority — so
  "Pause all agents" stops the driver on its next action, and typing can be interrupted mid-field.

## What is deliberately not built

- **No second browser.** The adapter drives the tab the person is looking at. A Playwright sidecar
  would run a browser inside a browser, with none of the logins.
- **No element-affordance classifier yet.** `get_dom_outline` gives tag/role/text but not
  `input[type=search]`, so a search box is typed into and then submitted with Enter — the person's own
  gesture — rather than in one `search_eN` step. That is a fidelity difference, not a correctness one.
- **No typing model.** Jev never generates text; the fallback takes a quoted phrase from the task, else
  strips instruction words. The trace reports what was typed, so a field filled with task keywords is
  never presented as a generated answer.
- **Cloudflare or another gateway** is another `JevTransport`; the loop never learns which carrier ran
  it.

## Carriers

`JevCredentials.resolve()` picks the first of:

1. `OPENCODE_API_KEY`
2. `OPENROUTER_API_KEY`
3. `TYPESAFE_API_KEY`
4. OpenCode's stored credentials — `~/.local/share/opencode/auth.json`, `opencode` then `opencode-go`

**Environment before file, deliberately.** `auth.json` is ambient: it belongs to the person's other
tools and can hold a key that has since been rotated or revoked. A stale entry there must not shadow a
working key the person just exported — that failure looks exactly like "Jev is broken". Exporting a key
is a per-run choice, so it wins; the stored key is the convenience fallback.

Each carrier carries its **own** endpoint *and* model id, which is why they are one value rather than
three parameters:

| Carrier | Endpoint | Model |
|---|---|---|
| OpenCode | `opencode.ai/inference/systemone/v1/systemone` | `jev-1.13` |
| OpenRouter | `openrouter.ai/api/alpha/decisions` | `~typesafe/jev-latest` |
| TypeSafe | `api.typesafe.ai/v1/systemone` | `jev-latest` |

OpenRouter is **not** a chat-completions shim: its Decisions API takes the same `{model, state,
questions}` body and returns the same typed answers, so nothing parses prose. It is also the carrier
whose key exists on this machine, which is what made the live run possible.

An **expired** key is still found and used — the 401 is surfaced, never silently skipped. Skipping it
would make "it stopped working" indistinguishable from "it was never set up".

## Running it

Check the credential path first — one live call, no browser:

```bash
./scripts/jev-smoke.sh
```

Then share a tab with a connected agent and use the sidebar field:

```bash
swift run crab-browser
```

Without a key the field names the three ways to add one instead of failing silently. The tests never
need a key: `ScriptedTransport` supplies typed answers, so every gate and recovery rule is exercised
offline.

## Live result

Measured on this machine, 27 Oct 2026:

- Both stored OpenCode keys answer `api_key_expired`. That is a console-issued key, not a session
  token — signing in again does not renew it. A fresh one exported as `OPENCODE_API_KEY` wins over
  every other carrier.
- The saved OpenRouter key works. `jev-smoke.sh` answers in one line
  (`noul 0.96`, ~$0.00001).
- **The loop ran against live Jev**: scripted page with one link, task "open the grind size guide".
  Step 1: `click e1`, confidence 0.99, goal 0.18, stuck 0.44. Status `done`, final URL the target page,
  446 input / 71 output tokens, ~0.9 s. The transport reports the effective snapshot
  (`typesafe/jev-1.14-20261014`), not the alias it was asked for.
