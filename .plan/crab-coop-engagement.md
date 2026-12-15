# CrabScape premium co-op engagement

Direction: a premium browser for agent/human co-op use, Rune front end, polished with Agentic UAT.

## Team
- EM: `ses_dbd7616d4ffeeOVCd9qudJoS4J`
- PM: `ses_dbd7616d3ffea3XsEJXjYX7JF0`
- UX: `ses_dbd7616cdffeSKuBSAQEKjSg0m`
- UI: `ses_dbd7616ccffem3uYz9b5xyttQ2`
- Autofill bug: `ses_dbd5b664cffe0ySz6dTo4TY19a`

## Product (PM)
Target: someone already running a local MCP agent; the agent is a second user, never the buyer.
Premium = no surprises, legible actions, reversible/durable work, quiet chrome, speed.
Bets: (1) one-gesture handoff from page context; (2) trust surface: approval card + durable review inbox (accept / request changes / discard); (3) visible agent workspace with provenance.
Cut: always-on agent column, inert composer, multi-session routing, bundled model, decorative effects.

## Journey (UX)
Approval card with target, argument summary, queue position, 120 s countdown, focus Deny, scoped keys.
Live agent-tab strip with Peek; activity rows with target.
Page-change receipt with Revert / Open tab.
Share this tab (revocable) + working composer; Take over / Keep with agent.
Per-call Stop, truthful failures, Retry / Take over / End; session-allow list with Revoke.

## Design (UI)
Four-state presence (idle/working/waiting/blocked) with shape + word + elapsed; `presence.*` tokens.
Activity rows as sentences with targets, grouped by turn.
One shared approval component as a side sheet: action + target, agent, reason, countdown; Allow once primary, session secondary, Deny quiet.
Handoff card with Take over / Let it continue.
Agent layer recessed and collapsible; human chrome opaque.
Motion: 120 ms presence fade, 180 ms approval spring, reduce-motion honoured.
Type: 13/16 medium action, 12/18 regular target/reason, 11/12 mono timestamps.

## Engineering (EM)
Agentic UAT = drive the running app through control socket + agent endpoint, evaluate declarative JSON scenarios, emit evidence receipts.
Wave 1 (delivered): richer control snapshot, overlay ops, `scripts/agentic-uat.py`, scenario runner, 8 Python tests, `scripts/uat/shell-smoke.json`; Rust 184 tests.
Wave 2: live handoff scenarios on `--agent-ui --agent-journey --disposable` with an MCP client (approval parking/decision, ownership, pause/resume/end, page read/action, page-text/screenshot evidence).
Wave 3: continuous UAT ratchet for the 20 desktop tools and chrome surfaces, evidence baselines, regression gate, CI.

## Open
- Approval-card focus ownership.
- Autofill popup click bug (in progress).
- No live UAT run yet (no launch allowed in this pass).
- All changes uncommitted; dist/ predates the last waves.
