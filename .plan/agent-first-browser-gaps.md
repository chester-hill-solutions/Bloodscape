# Agent-first browsers — what leaders ship, and the gaps in CrabScape

**Date:** 2026-11-16. **Role:** supporting product research; [MASTER-PLAN.md](../MASTER-PLAN.md)
owns scheduling and current status. **Method:** the research was driven *through CrabScape itself*, not an
external fetcher. A disposable build ran with `--agent-journey`; this session connected to its MCP
socket (`rust-agent-journey.json`), held the grant `read:sidebar`, `read:page`, `act:tabs(own)`,
and used `open_tab`, `wait_for_navigation` and `get_page_text` to load eleven public pages and read
their text. The agent's own tab did every request.

Raw evidence: `.cache/crab-rust/research/manifest.json` and `<slug>.txt` (local, git-ignored).

**Status 2026-11-18.** R5.1 interaction is repaired and accepted (72 requests / 10 checks), and the
branch is merged into the Harbour UI branch. `get_dom_outline` now runs through the interaction
journey (75 requests / 11 checks). The action surface is complete for the catalogue's
`scroll`, `select_option`, `press_key` and `scroll_into_view`, so the journey exposes 20 executable
tools under the explicit interaction grant (101 requests / 16 checks). `screenshot` captures a
displayed tab through the DevTools surface and refuses a tab with no displayed surface. The agent
control surface (activity, pause/resume/end, sensitive-site approvals) is also landed. The next
product gap is in-app chat/memory and the remaining browser journeys, not more transport work.

This memo deliberately covers only the **product-level agent-first browser** ground. Evidence verbs,
value provenance, protocol currency, WebMCP/`llms.txt`, the tool-catalogue token budget and the eval
harness are already in `.plan/agent-landscape.md`, `.plan/agent-landscape-2.md`,
`.plan/agent-surface-gaps.md` and `.plan/agent-benchmark.md`; they are referenced, not repeated.

## What the browser actually read

| Source | Final URL | Read |
|---|---|---|
| Perplexity Comet | `perplexity.ai/comet` | 1.2k chars — marketing page |
| OpenAI Atlas | `openai.com/index/introducing-chatgpt-atlas/` | 10.9k |
| Dia | `diabrrowser.com` | 3.0k |
| Edge Copilot | `explore.microsoft.com/.../edge/copilot` | 9.8k |
| Chrome / Gemini | `blog.google/products/chrome/google-chrome-gemini-ai/` | 0.4k (cookie wall) |
| Browser Use | `browser-use.com` | 2.0k |
| Browser Use repo | `github.com/browser-use/browser-use` | 11.7k |
| Browserbase docs | `docs.browserbase.com/welcome/introduction` | 3.1k |
| Playwright MCP | `github.com/microsoft/playwright-mcp` | 16.1k |
| Stagehand | `stagehand.dev` | 4.2k |
| Anthropic computer use | `anthropic.com/news/developing-computer-use` | 9.4k |

Two limits of this pass: the Browserbase homepage returned an empty document (JavaScript/consent);
the Chrome blog returned a consent wall. Comet/Dia pages are marketing, so they give positioning,
not internals. The repo and docs pages are the substantive ones.

## Each leader's defining bet

- **OpenAI Atlas** — the agent is the browser's context. *"ChatGPT can remember what you've explored
  … Browser memories let ChatGPT remember context from the sites you visit."* Agent mode works with
  browsing context and *"may ask you if it should start opening tabs and clicking in your
  browser."* It pauses on sensitive sites, offers a logged-out mode, and cannot reach files, other
  apps or extensions. This is the clearest product answer to *permissioned autonomy*.
- **Dia** — context across applications: *"Dia digs into your full context, across GSuite, Teams,
  tabs, and more"*, with a Morning Brief and separate profiles for work/personal.
- **Edge Copilot** — tabs as the context: *"using your tabs to compare options, surface key
  details"*, a sidepane, optional memory, and tasks handled in one place.
- **Perplexity Comet** — a cross-platform assistant that acts: builds, emails, shops, plans, on Mac,
  Windows, iOS and Android.
- **Browser Use** — *"the model, a REPL and CDP"*: a task becomes Python against raw Chrome DevTools
  Protocol; cloud browsers, structured outputs, domain restrictions and domain-scoped secrets.
- **Stagehand** — *"Playwright was built for testing, Stagehand is built for agents"*: Act / Observe
  / Extract, self-healing selectors, an extension next to the browser, OTel and WebMCP.
- **Playwright MCP** — deterministic perception without vision: *"structured accessibility
  snapshots, bypassing the need for screenshots"*, `--background` control that does not focus tabs,
  isolated profiles, and a recommendation that coding agents prefer **CLI + skills** over large MCP
  tool schemas.
- **Anthropic computer use** — the screenshot/coordinate loop, self-correction and retry; the safety
  framing that actions need deliberate access.

## Where CrabScape stands today

Live, from the app's own capability report:

| Surface | Grant | Tools |
|---|---|---|
| Read endpoint | `read:sidebar` | 7: `list_windows`, `list_spaces`, `list_tabs`, `get_tab`, `get_active_context`, `list_profiles`, `capabilities` |
| Journey endpoint | `read:sidebar`, `read:page`, `act:tabs(own)` | 10: the above plus `open_tab`, `navigate`, `wait_for_navigation`, `get_page_text` |

The catalogue advertises 70+ tools, but the grant decides. A live call to `get_page_text` without
`read:page` was refused with *"an approval granted after the fact is not an authorization"*, and
`open_tab`/`navigate` without `act:tabs(own)` were refused the same way. The journey grant gains page
read and own-tab navigation in that 2026-11-16 run; the interaction preview now adds click, fill,
press_key, select_option, scroll, element handles and a DOM outline. Screenshots and memory remain
outside it.

That is a strong boundary model. It is also a narrow product surface next to what the leaders ship.

## Gap matrix

Severity: **P0** blocks an agent-first product; **P1** blocks parity; **P2** is depth.

| # | Gap | Leaders | CrabScape today | Sev |
|---|---|---|---|---|
| 1 | **Interaction + perception** — click/type/fill/scroll/select; accessibility snapshot, handles, screenshot | Atlas opens tabs and clicks; Browser Use drives CDP; Playwright uses accessibility snapshots; Stagehand Act/Observe | Interaction now covers click, fill, press_key, select_option, scroll, scroll_into_view, element handles and a top-document DOM outline. Screenshot captures a displayed tab through the DevTools surface (background agent tabs are refused `not_displayed`); frame-scoped reads remain catalogue-only | **P0 (narrowed)** |
| 2 | **Agent-mode UX** — a task/conversation thread, explicit approval before acting, pause/stop, sensitive-site gate, logged-out mode | Atlas asks before opening tabs and clicking, pauses on financial sites, offers logged-out mode; Edge sidepane; Dia/Comet assistant surfaces | Agent column now shows a bounded activity feed and Pause/Resume; sensitive origins (banking, government identity, webmail) park the call for Allow once / Allow session / Deny in the page area. No in-app chat yet | **P0 (narrowed)** |
| 3 | **Memory / context** — remembered pages and cross-source context | Atlas browser memories; Edge memory; Dia across GSuite/Teams/Slack/Notion/tabs | History, bookmarks and downloads are stored per profile, but no journey tool exposes them and there is no memory | **P0/P1** |
| 4 | **Tasks, background and parallel work** — queue, background runs, multiple agents, cloud browsers | Atlas agent mode; Browser Use Cloud; Browserbase sessions; Stagehand evals | One owned-tab connection; background tab yes, task queue/parallel agents/cloud no | **P1** |
| 5 | **Auth, secrets and permissions** — domain-scoped credentials, permission grants, logged-out mode | Browser Use `sensitive_data` scoped by domain; Playwright `--grant-permissions`; Atlas logged-out mode | Full grant defines `use:secret`, `upload_file`, `act:profile`; journey lacks them; no UI or per-site scope | **P1** |
| 6 | **Interop** — MCP clients, CLI/skills, CDP/Playwright, WebMCP | Playwright MCP; Browser Use CDP; Stagehand WebMCP; leaders ship SDKs and CLIs | Bespoke MCP over a Unix socket; 46 kB / ~11.5k-token catalogue (already measured); no CDP, no CLI/skills, macOS-only | **P1** |
| 7 | **Reliability and observability** — self-healing, traces, structured outputs, evals | Stagehand self-healing + OTel; Browser Use structured outputs and action highlights; published task suites | Timeouts and an audit JSONL; no traces, no self-healing, no eval runner (see `agent-benchmark.md`) | **P2** |
| 8 | **Reach** — platforms and distribution | Comet: Mac/Win/iOS/Android. Dia: macOS/Windows. Atlas: macOS at launch | Rust host is macOS-only (AppKit/CEF host, `.app` packaging) | **P0 for reach** |

### What is *not* a gap — protect it

Explicit per-session **capability grants**, a **separate agent profile/space**, **own-tab
ownership**, **audited calls**, refusals that explain the missing capability, and **no unmediated
DevTools**. Atlas, Edge and Dia lean on settings and trust; Browser Use and Browserbase lean on
separate cloud/container browsers. CrabScape's model is stricter than both and should not be traded
away for parity.

## What remains (MASTER-PLAN owns the order)

1. **R3 — browser journeys and chat.** Space/folder organization, panes/windows and adaptive
   Harbour layouts; real chat and Snip only when their backends exist. The control surface is
   landed, so this is the remaining visible product work.
2. **R5 — agent depth.** Frame-scoped reads, the remaining declared wait/console verbs, and the
   daemon/CLI/transport slice. Keep the grant model: the journey holds `act:tabs(own)`, not the
   person's tabs, and the 20 executable tools stay compatible.
3. **Memory and context, scoped.** Read tools for recent history/bookmarks/downloads in the current
   profile, plus an explicit, inspectable memory store. This is Atlas's clearest product advantage
   and we already persist most of the raw data.
4. **Interop.** A stdio MCP entry point and a CLI/skills mode (Playwright's own advice: large tool
   schemas are a context tax), then a CDP bridge for Browser Use/Playwright-class clients.
5. **Reach.** A Linux X11 host is the tractable first port; Windows follows with sandbox/helper
   packaging.

The one-line version: **the leaders ship an agent that can see, remember, ask and act; we now ship
bounded acting and per-action approval, but not memory, chat or reach.**
