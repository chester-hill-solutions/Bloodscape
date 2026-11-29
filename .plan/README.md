# `.plan/` — designs, contracts and records

[MASTER-PLAN.md](../MASTER-PLAN.md) is the **only working plan**. It reconciles the live
Rust browser (`rust/`), all open GitHub issues, known defects, workspace hygiene, and active
design specs onto one document; it schedules work, orders the milestones and names their
exits. Nothing in this folder is a queue: a document here either specifies *how* something
must behave, records *what was done and why*, or researches what the field does. If one of
them says "next", that sentence is history — [MASTER-PLAN.md](../MASTER-PLAN.md) §3 is the
answer.

Files are dated where the date matters. Where a file's own header says it was superseded, believe
the header.

## Designs the plan cites

| Document | What it settles |
|---|---|
| [shell-on-core.md](shell-on-core.md) | R9 S1–S5: the `BrowserCore` boundary, what moves behind it, and the shared journey both engines run. |
| [pane-workspace.md](pane-workspace.md) | Panes: the typed layout, drop positions, the tab-row controls, and the W0–W4 windows design. |
| [headless-linux.md](headless-linux.md) | R8: the headless service, container hardening, and what is explicitly outside its bar. |
| [harbour-design-target.md](harbour-design-target.md), [harbour-feel.md](harbour-feel.md) | R3's approved layout and feel rules (HAR-1…HAR-6). |
| [profile-parity.md](profile-parity.md) | R2.1: identity, switcher, private space and persistence projection. |
| [agent-mode-ux.md](agent-mode-ux.md) | The agent column and approval surface. |
| [mcp-events-integration.md](mcp-events-integration.md) | MCE-01…06: assigned-agent messages and explicit handoffs. |
| [basic-browser-validation.md](basic-browser-validation.md) | The 75 required cases behind the gate ledger. |
| [rune-cef-osr.md](rune-cef-osr.md) | R10: Rune as the only shell, CEF windowless rendering, and the removal of CDP from the product path (OSR-1…10, M0–M6). |

## Contracts and specs still binding on behavior

Interaction and agent surface: [design-1-surface.md](design-1-surface.md),
[design-2-review.md](design-2-review.md), [design-3-guards.md](design-3-guards.md),
[native-controls.md](native-controls.md), [browser-task-driver.md](browser-task-driver.md).

Shell and surfaces: [rune-ui-migration.md](rune-ui-migration.md) (U0–U6 contracts),
[simplify-chrome.md](simplify-chrome.md), [page-sessions.md](page-sessions.md),
[page-agent-workspace.md](page-agent-workspace.md),
[conversation-threads.md](conversation-threads.md),
[saved-conversations.md](saved-conversations.md), [session-delivery.md](session-delivery.md),
[guided-agent-setup.md](guided-agent-setup.md), [client-specific-setup.md](client-specific-setup.md).

Architecture notes: [e1-controller-per-window.md](e1-controller-per-window.md),
[read-only-client.md](read-only-client.md),
[rust-headless-extraction.md](rust-headless-extraction.md) (historical contract reference).

## Records

Dated evidence and reasoning, kept because the plan's claims should be checkable:
[field-notes-5.md](field-notes-5.md), [field-notes-6.md](field-notes-6.md),
[field-notes-7.md](field-notes-7.md), [field-notes-8.md](field-notes-8.md),
[field-notes-9-10.md](field-notes-9-10.md), [reconciliation.md](reconciliation.md),
[issue-truth-audit.md](issue-truth-audit.md),
[code-evaluation-2026-10-25.md](code-evaluation-2026-10-25.md),
[r5.1-repair.md](r5.1-repair.md), [cooperation-build.md](cooperation-build.md),
[reliability-remediation.md](reliability-remediation.md),
[readiness-evidence-navigation.md](readiness-evidence-navigation.md),
[cef-shutdown-latency.md](cef-shutdown-latency.md), [quit-reliability.md](quit-reliability.md),
[popup-widget-input.md](popup-widget-input.md), [frames-oopif.md](frames-oopif.md),
[pane-focus.md](pane-focus.md), [demo.md](demo.md),
[browser-decisions-2026-11.md](browser-decisions-2026-11.md),
[ux-24-of-28.md](ux-24-of-28.md), [ux-command-surface.md](ux-command-surface.md),
[cursor-feedback.md](cursor-feedback.md),
[work-result-observations.md](work-result-observations.md).

## Research

[agent-landscape.md](agent-landscape.md), [agent-landscape-2.md](agent-landscape-2.md),
[agent-first-browser-gaps.md](agent-first-browser-gaps.md),
[agent-surface-gaps.md](agent-surface-gaps.md), [agent-benchmark.md](agent-benchmark.md),
[ardia-benchmark-research.md](ardia-benchmark-research.md),
[browse-learnings.md](browse-learnings.md),
[browseros-learnings.md](browseros-learnings.md), [kitesurf.md](kitesurf.md),
[mcp-protocol-currency.md](mcp-protocol-currency.md),
[rune-framework-research.md](rune-framework-research.md).

## Not here

The retired schedules (`next-steps-orchestrator`, `orchestration-pipeline`,
`engineering-breakdown`, `w0-w1-execution-spec`), the program history (`PLAN-HISTORY.md`) and the
subsystem handover (`HANDOVER.md`) are in git history, as are the Swift application and the Rune/CEF
spike — see [evidence/README.md](../evidence/README.md). The acceptance those documents carried now
lives where the work does: per-ID ARD contracts in
[ardia-benchmark-research.md](ardia-benchmark-research.md#adoption-register-ard-ids-2026-11-11),
KIT contracts in [kitesurf.md](kitesurf.md), and the invariants in
[ARCHITECTURE.md](../ARCHITECTURE.md).
