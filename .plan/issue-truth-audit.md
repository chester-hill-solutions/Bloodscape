# Issue truth audit — what the code says, 2026-11-07

The issue queue was written from documentation and research. Two items (`#8`, `#20`) were then found
to describe features that already exist. This file is the systematic answer: every open item checked
against code, with evidence. Issues are being corrected or closed to match.

Method: read the code, not the docs. Status is `implemented` / `partial` / `missing`; a `partial`
carries the precise delta. Anything `implemented` is closed or converted into its remaining question.

## The finding that is a defect, not a gap

**`agentReclaimTabs` has no production caller.** `BrowserController` implements it with careful
rules — last-pane, active-pane, kept tabs skipped — and only tests invoke it
(`Tests/FeaturesTests/AgentReclaimTests.swift`, `ReliabilityRemediationTests.swift`,
`CooperationAuthorityTests.swift`). Session end calls `agentDetachSession`, which deliberately leaves
tabs alive. So the behaviour that `AgentSurfaceHost.open_tab` documents at its call site — "§8
reclaims a session's tabs when it ends" — does not happen. Filed separately; it is the highest-value
item in the queue because it is a documented safety property that silently does not hold.

**Resolved 2026-11-07, with a correction.** The trigger named in the first draft — "page-session
end" — does not exist. A page session is per tab, durable, and has no close operation, so wiring
reclaim to it was impossible. The explicit close the design meant is the person **ending a session**:
the panel's "Disconnect all", the per-agent disconnect, and the HTTP kill switch. Those reclaim now,
through `agentReclaimTabs`. An involuntary end — a one-shot `crab exec` finishing, a crash, the idle
reap, an app shutdown — still detaches and leaves the tabs, which is exactly H5. `AGENT-SURFACE.md`
§8 records the distinction.

## The table

| # | Item | Status | Evidence | Delta |
|---|---|---|---|---|
| 9 | Blocking agent→person hand-off | partial | `AgentSurfaceHost.swift:2270-2287` (blocks, semaphore), `:3363` (300 s fixed), `ToolCatalog.swift:515` (no `tab_id`) | Blocks, but tab scope is whatever `select_page_session` last set; deadline never pauses; late answer discarded (`:3941-3943`); tab close/target change never cancels; only session close does |
| 10 | Person interaction result shape | partial | `AgentSurfaceHost.swift:2292-2306`, `:4350-4351`; `WorkItem.swift:27-33` | `ask_user` = text + `cancelled`; `request_permission` = one boolean, so deny and dismiss are identical. Work review *does* carry explicit decisions — do not generalise |
| 12 | Per-session origin allowlist | missing | `PolicyEngine.swift:144-148` (scheme gate only); `FilterList.swift:452-454` (`allowedHosts` is ad-block exceptions) | Nothing restricts *where* an agent may navigate, only the scheme |
| 13 | Journal / trajectory | **built 2026-11-07** | `AgentJournal.swift`, `ToolCatalog.swift` (`get_journal`), `AgentSurfaceHost.journalise` | Per-session `journal/<session>.jsonl`: tool, redacted arguments, outcome, duration, bounded preview, call id, run steps. Redacted and capped at write, `0600`/`0700`, pruned at 7 days or 50 sessions, readable by the agent through `get_journal`. The digest is unchanged and still separate |
| 15 | Failure prose says what was lost | **built 2026-11-08** | `AgentSurfaceHost.swift:73-97` (`hint` = "the repair"); loss naming exists at `AgentNativeControls.swift:44`, `AgentNavigationObserving.swift:236` | **Landed:** `ToolFailure.loss` in `structuredContent` — `resource`, `extent` (`total`/`partial`), `boundary`/`unit` for the reply backstop; prose unchanged. `ToolFailureTests` pin the mapping |
| 16 | Blocking real-browser CI | **built 2026-11-08** | `check.yml:38-39` (gates = build + test only); `release.yml:97` → `release-boundary-smoke.sh:76,140-151` | Release tags do run the signed bundle and drive real MCP tools, but only a boundary fixture. **Landed:** `.github/workflows/browser.yml` builds a disposable debug bundle on every PR, runs `release-boundary-smoke.sh`, and runs `scripts/browser-task-smoke.sh` (read, click, verify by re-reading, upload from the inbox, native chooser declined, close, leak checks). Blocking, no retries |
| 17 | Soak / stability criteria | missing | `capacity-smoke.sh:3-8,55` (exec-slot contract) | No fault injection, no growth/leak measurement, no baseline |
| 19 | `run` projection | **built 2026-11-08** | `ToolCatalog.swift:543` (steps + timeout only); `AgentSurfaceHost.swift:3144-3147` | **Landed:** `summary_only` omits payloads; a step's `keep` projects top-level fields; provenance and outcomes are unchanged |
| 21 | Tool-name rename policy | missing | `ToolCatalog.swift:558-581` (`unimplemented`, empty — a different mechanism) | No alias table, no deprecation flag; a rename is immediately `unknown_tool` |
| 22 | Page-declared interfaces (WebMCP) | missing **by decision** | `AGENT-SURFACE.md:21` — "a web page is never a principal — no WebMCP / `navigator.modelContext` tool is ever surfaced"; also `:1404-1405` | Not an oversight. This is a recorded refusal that would have to be reopened deliberately |
| 23 | Injection evaluation tier | partial | `AgentSurfaceAdversarialTests.swift:6-16` (transport), `BrowserSnapshotTests.swift:119-123` (provenance labelling) | Transport robustness and labelling are tested; there is no agent-behaviour corpus, no runner, no paired utility/security score |
| 24 | Published benchmark adapter | missing | none | No adapter, corpus, judge or runner |
| 26 | Durable execution | missing | `AgentActionPerforming.swift:38` ("do not survive a relaunch"); `AgentSurfaceHost.swift:3443-3457` | Nothing resumes; a session that dies mid-`run` loses the in-flight step. Data is durable, execution is not |
| 27 | Session budgets / spend | partial | `ToolCatalog.swift:1353` (1…50 steps), `:543` (120 s); `AgentToken.swift:74-76,141-166` (120 req/min, 4 sessions) | Per-call and per-rate bounds exist; no caller-set session budget, no cost/token reporting anywhere |
| 28 | Cross-session memory | missing | `WorkItem.swift:196-201`; `AgentSurfaceHost.swift:1491,1517` | Work and turns are keyed to the dead session id; nothing an agent writes is readable later |
| 29 | Vision-vs-DOM routing | partial | `ToolCatalog.swift:636` ("prefer click by fresh element handle") | One sentence of preference; no rule, no per-page probe, no "no addressable element here" signal |

## Checked and already correct

- `#6` console/network/performance — no such verb; `Sources` has no console reader.
- `#14` bot challenges — no match for any vendor marker or "just a moment"; a challenge page reads as
  ordinary text.
- `#18` catalogue budget and grant-filtered advertisement — landed (`ToolCatalog.advertised`).
- `#20` actionability — enforced (`actionableElement`); the open question is `set_field` /
  `select_option`, which are selector-addressed and bypass it.
- `#5` protocol negotiation, `title`, `annotations` — landed.
- `#7` skill — no `skills/` directory.

## What this changes about the queue

Not much is removed: most items are genuinely missing. What changes is **precision** — several are
smaller than filed (`#9`, `#10`, `#15`, `#27`, `#29`), two were wrong (`#8`, `#20`), one was a
recorded decision rather than an oversight (`#22`), and one is a live defect rather than a feature
(`agentReclaimTabs`). The remaining large absences are real: durable execution, allowlist, soak,
injection corpus, benchmark runner, memory. The journal — also listed as absent here when this was
written — was built on 2026-11-07 (row 13), so the list above has shrunk by one.
