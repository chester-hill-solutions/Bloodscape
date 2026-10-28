# Browser observations beside agent results

Make the evidence behind an agent result inspectable without treating a claim or input receipt as proof of an external outcome.

## Product slice

- Person-triggered **Check result** beside the canonical agent claim in work review.
- Read existing referenced pages, with an optional person-entered exact confirmation phrase.
- Show captured page text, address and time, literal phrase found/missing in the capture, and explicit incomplete/unavailable/changed-page states.
- Keep all new observations and check phrases in this browser session. They never enter workspace persistence, agent responses or audit logs.

The current page read exposes rendered text. It cannot verify a form field value, payment, server-side save or submission. Matching a phrase means only that the page reported that literal text at check time.

## Guardrails

- Never create a tab/browser, fetch another page, grant agent access, change sharing, select a page/conversation, open a panel or move native keyboard focus to perform a check.
- Bind to canonical work ID/revision/author/tab references. Recheck tab identity, document, URL and profile across every asynchronous read.
- Private and unresolved profiles are skipped. Bound metadata, excerpts, pages, time and retained cards.
- New checks replace older checks only for the same work generation. Changed work cannot inherit a prior result's evidence.
- Review decisions remain explicit person actions. Captures are historical observations; live page changes can make them stale.

## Work

- [x] Inspect work review, rendered-page reads, privacy and authority boundaries.
- [x] Add bounded observation state, canonical capture and meaningful regression tests.
- [x] Add result card UI and wire person-only checks into work review.
- [x] Exercise positive/negative observations against a real CEF fixture; run native keyboard/focus/layout checks.
- [x] Run full gates, package a separate development preview, and record verification.

## Verification

- Initial product build passed. All 16 focused observation tests passed, including exact Unicode
  matching, partial captures, unchanged workspace/agent data, stale work, cancellation, overlapping
  checks, same-address navigation, replacement engine identity, private/unresolved profiles,
  missing browsers, metadata limits and cache eviction. Two additional passive privacy-boundary
  regressions are being added without production test hooks.
- Independent review found and fixed two presentation risks: same-address reloads now invalidate
  the observation view through observable navigation state; agent revisions retain stable phrase
  field and button identities rather than displacing native focus. The stored checked phrase is
  separate from edits intended for the next check.
- The DEBUG real-CEF cooperation probe now checks absence before person submission, literal
  presence afterward, historical evidence after navigation, unchanged workspace/authority/focus,
  and empty observation state on relaunch. Native fixture preparation is in progress.
- Full gates passed: **1,346 tests** (697 XCTest + 649 Swift Testing), including 18 new observation
  regressions, engine/terminal seams, no-ambush/self-test and the documented test count. The two
  final privacy regressions seed earlier runtime entries at a changed policy boundary; they do
  not add or claim a live profile-mutation API.
- Packaged CEF probe passed all **27 checks**, including missing confirmation before person
  submission, found confirmation afterward, historical capture after page navigation, unchanged
  workspace/authority/native responder, and no live observations after a real process relaunch.
  Evidence: `/private/tmp/crab-coop-handoff-d3vo2anf`.
- Native QA passed against a separately identified app and fresh local profile. Return starts a
  check; a native fixture submission changes missing to found; phrase edits keep the earlier
  checked phrase; same-address reload marks the capture historical. A controlled agent revision
  removed page references while preserving native field focus and the unfinished Unicode phrase;
  a subsequent literal key appended in that same field. No-reference checks give a visible reason.
  Workspace, MCP work payload and audit files contain none of the observation fields or person-only
  check phrases. Native quit exited normally; the fixture is stopped. Evidence:
  `/private/tmp/crab-result-ui-z67ch8yd/native-ui-verification.json`.
- The first native screenshot showed excessive repeated explanation in the narrow review panel.
  Condensed the card while retaining the checked phrase, page address/time, partial/historical
  labels and explicit work-change failures. Full gates pass again after this UI change.
- Final compact-layout native pass (`/private/tmp/crab-result-ui-q2vlco7z`) verified Return-to-check,
  missing confirmation, person submission, matching confirmation and readable review controls in
  the 380-point panel. Native quit exited zero; both native fixtures/peers are stopped.
- Final artifact: `dist/CrabScape-Evidence.app`, debug, locally ad-hoc signed. Deep/strict signature
  verification and whitespace checks pass. Original running browser bundle/profile were left
  intact. Developer ID signing/notarization and semantic verification of website transactions
  remain outside this local preview. Page-text snapshots are deliberately session-only.

## Implementation

- `WorkObservationModel` owns bounded runtime captures, checked phrases and generations.
- `BrowserWorkObservations` performs person-only existing-tab reads and passive currentness/privacy
  projection. No agent protocol, durable work schema or engine capability was expanded.
- `WorkObservationView` presents the claim's independent captured text and explicit match scope;
  `WorkInboxView` and `AgentWorkPanel` wire the explicit action without changing person attention.
- `WorkObservationTests` covers canonical identity, asynchronous races, limits, private policy,
  exact matching, historical pages and unchanged workspace/agent state.
- `CooperationSmoke` exercises real CEF before/after observations and relaunch boundaries;
  `coop-result-probe.py` supplies the disposable native-review fixture and controlled resubmission.
- README and agent-surface documentation describe the feature, scope and session-only retention.
