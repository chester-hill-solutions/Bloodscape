# Dependable agent work and everyday navigation

The user authorized doing the feasible next improvements. Preserve all existing work, the
person-opened UI rule, isolated profiles, fresh consent, and browser-enforced page authority.

- [x] Observe connection, recent pickup and actual replies as distinct readiness facts.
- [x] Preserve drafts through disconnect and offer explicit retry with fresh consent.
- [x] Accept source quotes only when they literally match the excerpt the person sent.
- [x] Revise a selected reply passage while preserving text outside its exact Unicode range.
- [x] Add keyboard search across the current profile's tabs and history.
- [x] Test the bundled browser with an authenticated real agent client where available.
- [x] Run full gates and rebuild the development app.

The browser still runs no model. Live model integration is an explicit, bounded test using a
disposable local fixture and the existing authenticated CLI. The broken PATH Codex wrapper is
not modified; a working binary was found inside ChatGPT.app. No credentials are read or copied.
Source quote matching verifies the captured text, not factual correctness. Website transactions
are not rolled back; local reply revisions retain their previous answers for review.


## Verification

- `./scripts/check.sh`: all gates passed, 1,167 tests (697 XCTest + 470 Swift Testing).
  Focused coverage included 5 source-evidence XCTest cases and 65 Swift Testing cases across request
  lifecycle, exact source quotes, Unicode revision ranges, native selection, readiness, profile
  isolation, search ranking, and both transports. A split-surrogate selection regression was found
  and fixed by sharing character-boundary validation between native UI and the revision model.
- `CRAB_CONFIGURATION=debug ./scripts/bundle.sh`: app and both clients rebuilt; deep strict local
  signature verification passed. Artifact: `dist/CrabScape.app`.
- Deterministic packaged probe passed at `/private/tmp/crab-coop-handoff-zodblewq`.
- Authenticated real Codex probe passed with the installed bundled CLI 0.164.0-alpha.11.1:
  `python3 spike/tools/coop-handoff-probe.py --real-agent`. A real model answered the Cedar shuttle
  question with a matched source quote, handled a follow-up, returned the selected time replacement,
  and the browser preserved surrounding text and the prior reply. The client then exited normally;
  an unsent draft survived, a second client connected, and explicit session selection plus fresh
  consent delivered and answered that draft. Existing takeover, native text, review, background
  form handoff and pause cases also passed.
- Live evidence: `/private/tmp/crab-coop-handoff-iu6gzla1/cooperation-smoke.json`; client event logs,
  diagnostics and app log are in the same disposable directory. The runner cleaned up its app,
  client processes and HTTP fixture. It used only get_person_turns/answer_turn, read-only client
  execution, ephemeral session files and existing CLI-managed authentication. No global config or
  credentials were copied or edited.
- Visual inspection remains skipped per the user's earlier instruction. Native reply selection
  and keyboard navigation have structural/unit coverage; real CEF and real model delivery were
  exercised programmatically. Website form rollback and factual verification of answers remain
  outside this slice; source labels state exactly what was matched.
