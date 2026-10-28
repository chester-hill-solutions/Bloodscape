# Guided agent setup

Give a person a clear route from connecting their own agent to receiving a first browser reply.

## Boundaries

- Use observed connection, successful pickup and accepted-answer evidence. Connection identity cannot claim readiness.
- Configuration is copied only on an explicit click. Use the installed bundled bridge; report a missing executable instead of guessing at PATH. Never edit another application's settings or start its model.
- The first request uses an actual page excerpt, reviewed by the person with fresh consent. No synthetic text is labelled page-authored. Preparing setup never sends a request or shares a tab.
- Existing conversations, drafts, recipients and revision targets are preserved. Agent events never present setup, select a conversation/tab, or move native keyboard focus.
- Readiness remains runtime-only. Disconnect/reconnect requires evidence for the new connection.

## Work

- [x] Inspect connection, pickup, answer and context-preview contracts.
- [x] Add testable setup status and configuration generation.
- [x] Add guided setup to person-opened connection controls, retaining sharing and takeover.
- [x] Connect the first-question action with draft preservation and asynchronous intent checks.
- [x] Run focused and full checks, bundle a separate development preview, and verify the new flow on disposable local state.
- [x] Record results and update user documentation.

## Verification

- The 10 controller checks pass: selected recipient, fresh consent including agent profiles,
  unchanged drafts/revisions, canceled/dismissed reads, disconnects, page changes, newer typing,
  and passive pickup/reply observations.
- All 30 focused checks pass (22 new setup checks plus 8 existing readiness checks).
- Source seam and no-ambush checks pass. Swift 6.0.3 crashed while emitting a method-reference
  picker setter; an explicit setter closure compiles successfully with the same synchronous
  cancellation behavior.
- Initial full gates passed at 1,326 tests. The separate signed preview passed all 24 real-agent
  and save/relaunch checks in `/private/tmp/crab-coop-handoff-1jojj7o6`.
- First native pass (`/private/tmp/crab-setup-ui-368yp1vl`) verified copy feedback, configuration,
  real excerpt/consent, keyboard send, accepted reply without panel opening, unchanged Unicode
  follow-up, disconnected selection and normal quit. It exposed a genuine stale-timeline bug:
  frequent pickup events were compared to the older display tick and rejected as future evidence.
  Readiness now uses its live clock; future/rollback checks remain strict. A permanent regression
  covers frequent polling and expiration after polling stops.
- Second native staged pass (`/private/tmp/crab-setup-ui-6v2m13sz/native-ui-verification.json`)
  passed: connection only, pickup under frequent polling, 33-second staleness, renewed pickup,
  real excerpt with consent and Command-Return, accepted sourced reply, all three observed steps,
  unchanged Unicode follow-up and normal quit. Closed panels stay closed when the reply arrives.
- Made the setup background opaque using the native window color after a screenshot showed
  bright page content washing out secondary instructions through the material.
- Final full gates pass: **1,328 tests** (697 XCTest + 631 Swift Testing), engine/terminal seams,
  no-ambush/self-test and documented count. One existing event-delivery test returned an
  undiagnosed empty string under parallel load; its reader now has a monotonic five-second total
  deadline, retries interrupted reads and reports timeout/EOF/socket errors. A deterministic
  pre-attachment buffering regression passes. Production event ordering was already correct.
  Focused transport/event checks: 45 passed.
- Final bundle: `dist/CrabScape-Setup.app`, debug, local ad-hoc signed; deep/strict signature
  verification passes. A final QA copy from this artifact was checked against a bright page
  (`/private/tmp/crab-setup-ui-m3esx82n`): solid background and secondary instructions are legible,
  then normal native quit exits zero. All three disposable QA fixtures/peers are stopped.
  The existing browser and its original bundle/profile were left intact. Developer ID signing
  and notarization are outside this local development preview.

## Implementation

- `AgentSetupStatus` binds the three-step projection to the exact session in its readiness snapshot.
  It separates accepted reply history from current request-pickup freshness.
- `AgentMCPConfiguration` validates an executable regular-file sibling and safely encodes paths;
  missing bridge failures are visible. Copying never writes another application's configuration.
- `AgentSetupView` lives inside the person-opened cooperation controls, with explicit connection
  selection, copy feedback, configuration details, and cancellable page preparation. A disconnected
  selected session stays selected until the person chooses another connection.
- `continueAgentSetup` resumes existing work unchanged, or prepares an actual page excerpt for the
  selected live connection with fresh consent. Asynchronous completion respects newer person intent.
- `spike/tools/coop-setup-probe.py` supplies the disposable native fixture, independently released
  connection/pickup/reply stages, and retained peer/process evidence.
- README and agent-surface documentation describe setup, consent, configuration and evidence limits.
