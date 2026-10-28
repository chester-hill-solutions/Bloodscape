# Saved conversations and clearer task status

User: "Continue with the needful now that we're unlocked" after the recommendation to build
saved conversations and a clearer task view. Preserve the existing working tree and no-ambush
contract. The Mac is available for a final native UI check.

- [x] Add opt-in local conversation storage, with bounded/versioned/atomic saves and private-thread exclusion.
- [x] Restore drafts, source snapshots, answers and revision metadata without restoring delivery, consent or page authority.
- [x] Add Save/Stop saving controls, saved indicators, and a concise current-task status with its next action.
- [x] Exercise save, relaunch, recovery, privacy and explicit reconnect with permanent regressions.
- [x] Resolve the native multiline-editing and graceful-quit defects exposed by integration checks.
- [x] Run all gates, rebuild/sign locally, run real renderer/client probes and inspect the native UI.
- [x] Update product docs and record the completed verification and remaining limits.

Conversations are stored separately from the workspace: captured page references can intentionally
outlive or differ from restored tabs, and never authorize page access. Existing corrupt or future
archives must not be overwritten. Saving is per conversation and includes its future updates.
Stopping saving removes its local archive entry while retaining the live in-memory conversation.
Private contexts, live element handles, native document identities, consent and control grants are
never restored. Waiting requests become disconnected; restored context is captured history.

This milestone covers continuity and task clarity. Broader outcome recording and a full external
client setup wizard remain follow-up work. No publishing, credential copying, commits or pushes.

## Implementation and verification

- `ConversationArchive`/`ConversationStore` contain explicit saved thread records, bounded to
  100 threads/100 requests and 16 MiB encoded. Save/Stop flags update only after atomic writes.
  Private/unsaved threads are excluded; original corrupt/future files are preserved through later
  edits and attempted saves. Saved history is protected from ordinary in-memory pruning.
- Draft edits and replies autosave after 250 ms; pending save generations cannot resurrect a
  removed archive entry. The app flushes on window disappearance and termination.
- Restore is passive: no thread selection, panel, focus, consent, request delivery or page control.
  Source contexts detach from renderer document identities and handles; current-source lookup
  explicitly rejects that historical sentinel. Opening a saved draft with no recipient does not
  choose a newly connected agent automatically.
- Exact stale revision targets remain saved when a later reply arrives. Archive validity checks
  the immutable parent/source/quote, while submit/retry keep their separate latest-answer gate.
  The selected task shows Needs you and offers Review latest reply without erasing the instruction.
- Added 39 regression cases. Full **1,304 tests** pass (697 XCTest + 607 Swift Testing), alongside
  build, engine/terminal seams, no-ambush gate and planted-fixture self-test. Log:
  `/private/tmp/crab-continuity-check.log`.
- Native UI initially confirmed Command-Return sending but exposed plain Return selecting the
  field instead of inserting a line. The bounded TextEditor replacement now passes both native
  key checks: Return produces `Native multiline question\nb`, and Command-Return sends that exact
  multiline question. Its sourced reply renders beside the page, with the editor retaining focus.
- Added `--save-relaunch` to the packaged probe. It saves a conversation, edits the draft immediately
  before normal termination, and validates passive restoration in a second process. The first run
  exposed a genuine CEF quit hang previously hidden by test-runner cleanup. Embedded browsers now
  detach their child view only after accepted before-unload handling; they never request closure
  of the shared app window. Final CEF shutdown runs after close callbacks unwind. Input observer
  registrations are released before the framework unloads, including quit with active input.

## Final verification

- Clean packaged run with the authenticated client and `--save-relaunch`: 21 first-launch checks
  and 3 restoration checks pass. Both processes exit normally, including the last-edit flush and
  passive startup without focus, consent, agent reconnection or live source authority.
  `/private/tmp/crab-coop-handoff-87s9esw0/first-launch-smoke.json`
  `/private/tmp/crab-coop-handoff-87s9esw0/cooperation-smoke.json`
- Native QA in a separate app/profile verified explicit Save, saved indicators, Resume, full Unicode
  draft restoration, a disconnected original recipient, unchecked sending consent, historical source
  labels, multiline Return, Command-Return sending, sharing, takeover, handback with fresh-read
  wording, and Stop sharing. The fixed QA build then exited through native Quit without signals;
  both saved threads and the Unicode draft remained intact. Evidence and test archive:
  `/private/tmp/crab-continuity-ui-smv6utox/`. The fixture/server were stopped after verification.
- Packaged native input: 12/12 pass. Maximum-size work: 150 snapshot items, 151 in the fresh listing,
  six pages, largest full reply 1,034,322 bytes; old cursor/ownership refused after reconnect.
  `/private/tmp/crab-work-capacity-pskhy0gg/native-input.log`
  `/private/tmp/crab-work-capacity-pskhy0gg/work-capacity.json`
- `dist/CrabScape-Continuity.app` is the completed preview. Its strict deep local ad-hoc signature
  verifies. The separate bundle path preserves the running original app's resources. Temporary
  lifecycle diagnostics have been removed. Python probe compilation and whitespace checks pass.

Independent review found no further confirmed blockers in the archive or post-await authority
paths. Production Developer ID signing/notarization, broader outcome recording, and a full external
client setup wizard remain outside this milestone. Unsaved and private conversations intentionally
remain temporary. No deployments, credential copying, commits or pushes were performed.
