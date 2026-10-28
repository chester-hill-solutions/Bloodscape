# Conversation threads and recoverable drafts

User: "Keep going" after readiness, evidence, revisions, and keyboard search. The next
increment makes parallel page work usable: selecting another excerpt must not destroy an
unfinished question, and replies from another conversation must not displace current work.

- [x] Keep a bounded in-memory draft for each conversation; restore source, recipient, and
      revision target through explicit person selection, with fresh consent.
- [x] Add a compact searchable conversation chooser and show only the selected thread.
      Track unseen replies per thread without changing selection or focus on agent events.
- [x] Add explicit copy actions for replies and their captured sources.
- [x] Exercise cross-page draft recovery, background replies, revision recovery, and privacy
      with focused tests and the packaged real-renderer probe.
- [x] Run full repository gates and rebuild the development app.

Conversations remain session-only, including private contexts. No new persistence or model
invocation is introduced. Thread switching is a person action and never shares a page or
grants control. Preserve all existing dirty work and the no-ambush invariant.

## Verification

- The focused request, thread, revision, controller and real-transport suites passed (64 tests).
  A disconnected-recipient retry regression was caught and fixed without overwriting the retained
  question. Review also found and fixed inaccurate revision-preparation errors for oversized drafts.
- `./scripts/check.sh` passed all gates: 1,190 tests (697 XCTest + 493 Swift Testing), including
  23 new cases for thread drafts, bounded storage, source/recipient restoration, revision source
  protection, scoped unread counts, copying canonical evidence, and delayed preview races.
- Conversation storage is bounded to 100 draft records and 100 request records. Saved questions
  are at most 4 KiB UTF-8; oversized active text stays editable and cannot be silently retained
  by switching. Nonempty drafts and revision targets are never silently evicted.
- The new real-CEF probe uses two distinct local pages and never-submitted Unicode drafts. A
  deterministic external MCP peer gates the background reply until another thread is selected.
  It checks the selected draft, tab, native first responder, shared field-editor owner and key
  window, then restores and sends a targeted revision. The packaged run passed all 17 steps:
  `python3 spike/tools/coop-handoff-probe.py`, evidence at
  `/private/tmp/crab-coop-handoff-i25e6asf/cooperation-smoke.json`.
- `CRAB_CONFIGURATION=debug ./scripts/bundle.sh` rebuilt `dist/CrabScape.app` with the clients.
  Deep strict signature verification passed. The probe cleaned up its disposable app, client,
  and local fixture; global profiles and agent configuration were untouched.
- Visual inspection remains skipped per the user's instruction. The existing MCP wire contract
  did not change; this pass used a deterministic external peer with the real renderer rather than
  repeating the earlier authenticated model run. Native reply selection is recreated when its
  thread view remounts; the selected revision target and instruction are what draft recovery keeps.
