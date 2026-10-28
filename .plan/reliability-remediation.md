# Reliability remediation and clearer recovery

User: "Do the needful" after the code evaluation and usability assessment. Preserve all existing
work. First close the confirmed defects E1–E8; then verify the additional native/audit findings
and improve the connection, stalled-request, and keyboard recovery paths within existing UI.

- [x] E1: preserve durable data when tab restoration is off; never overwrite an unreadable store.
- [x] E2/E4: retain person takeover after sharing ends and recheck the final asynchronous read.
- [x] E3: persist distinct permission identities for separate personal profiles.
- [x] E5: paginate and bound work responses; keep the bundled client connected at capacity.
- [x] E6/E7/E8: preserve revision retries, prevent polling starvation, and respect newer focus intent.
- [x] Verify/fix popup handling, pending navigation, and audit target privacy.
- [x] Clarify connection and stalled-request recovery; support the main keyboard sending path.
- [x] Run permanent regressions, all gates, rebuild/sign the app, and rerun live browser/client probes.
- [x] Re-evaluate the changed paths and record remaining limits honestly.

Use automated verification only, as requested earlier. No credentials/global configuration,
publishing, commits or pushes are needed. Conversations remain session-only; kept work remains
durable. Agent events must never open a panel, switch context or take focus.

## Completed implementation and verification

- Permanent startup/recovery tests preserve original future-schema/corrupt bytes through new work,
  autosaves and another launch. Recovery uses a separate file and a persistent notice, while normal
  tab-restore settings preserve pins, profiles, archive and reviewed work. Temporary macOS path
  aliases are normalized consistently for recovery lookup.
- Stable profile storage identities scope permissions across engine-ID remapping. Old broad grants
  are discarded. Takeover retains agent tabs; explicit resharing transfers attribution so the old
  session cannot reclaim another agent's person-authorized work.
- Request retries preserve canonical revision targets. Waiting requests take precedence during
  history-inclusive pulls. Context capture and deferred composer focus check newer editor intent,
  native first responder and shared field-editor ownership. Native page input also advances intent.
- `list_work` uses signed session-bound snapshot cursors and measures complete nested replies
  against 1 MiB. The bundled live client traversed 150 full-size results (including worst escapes)
  in six pages, then a fresh listing of 151, without EOF. Maximum reply: 1,034,326 bytes. Old cursor
  and claims were refused after explicit reconnect. Evidence:
  `/private/tmp/crab-work-capacity-t66me39a/work-capacity.json`.
- Native popup handling suppresses the unmanaged duplicate; unrelated close callbacks cannot
  invalidate their opener. Navigation requested before async browser creation queues the latest
  URL. Both paths passed packaged renderer checks.
- A new live zoom fixture reproduced the additional coordinate bug. CSS geometry now normalizes
  at the CEF boundary to native view points using Chromium's verified zoom multiplier; native
  point lookup applies the inverse. Cached selection/cursor marks clear on zoom changes. The
  browser reports actual zoom percentage rather than the former incorrect level-based number.
- The same fixture exposed dropped pointer input after navigation when another native field owned
  keyboard focus. A fixed in-process renderer activation bit restores input without native focus
  changes. Activation is asynchronous across browser/renderer processes, so input now waits for its
  acknowledgment and revalidates document, cancellation and authority before fresh geometry/input.
  A per-tab observer stores only method ID/success, never input or page payloads; timeout, takeover,
  navigation and close cancel the wait. Production lifecycle resets readiness at control boundaries.
  The temporary diagnostic observer/logging has been removed.
- Final focus review found typing within an unchanged local field could evade identity snapshots.
  Physical key delivery in the browser's own window now invalidates delayed context previews;
  page takeover remains limited to actual page input. A permanent deferred-read regression covers it.
- Added **75 permanent regression cases**: **1,265 total** (697 XCTest + 568 Swift Testing).
  The full build/test, engine/terminal seam, no-ambush gate and planted-fixture self-test pass.
  Log: `/private/tmp/crab-remediation-check.log`.
- Final packaged deterministic scenario: **20/20 pass**, including pending navigation, managed
  popup, zoomed trusted input/inverse point lookup, preserved native editor, refusal after handback,
  fresh acknowledged input, pause and page control. Evidence:
  `/private/tmp/crab-coop-handoff-lsw0vbih/cooperation-smoke.json`.
- Authenticated Codex client: **20/20 pass**, including request pickup, sourced answer, passage
  revision, retained draft on disconnect and explicit reconnect. Only the existing disposable
  read-only fixture and two request tools were used; authentication remained CLI-managed.
  Evidence: `/private/tmp/crab-coop-handoff-1mwhtv39/cooperation-smoke.json`.
- Packaged native input: **12/12 pass**, including repeated Unicode, replacement/clearing,
  control keys, trusted clicks, wheel movement, actionability refusal and document-bound handles.
  Log: `/private/tmp/crab-work-capacity-t66me39a/native-input.log`. The combined permanent runner is
  `python3 spike/tools/coop-work-capacity-probe.py --native-input`.
- Debug bundle rebuilt at `dist/CrabScape.app`; `codesign --verify --deep --strict` passes with the
  local ad-hoc development signature. Python probe compilation and `git diff --check` pass.

## Re-evaluation and remaining limits

All eight confirmed findings have permanent regressions and are resolved in the checked working
tree. Independent follow-up reviews found no further confirmed blockers in startup/recovery,
revision/focus intent, transport sizing/cursors/audit, or sharing and post-await authority checks.
Dedicated renderer checks also verify the popup, queued navigation and zoom/input repairs.

Activation acknowledgment is distinct from native keyboard focus or a website completing an
action. Handback immediately revokes engine readiness and cancels pending activation; the live
negative/positive controls prove that a click without a new begin is dropped and a fresh
acknowledged begin permits input. The person's native field editor and text stay untouched.
`document.hasFocus()` can remain true after disabling emulation because Chromium's input path
focuses its widget; forcing blur would be a different operation and is not the handback contract.

As requested, verification was automated. Manual visual layout and native Command-Return delivery
remain unverified; the shortcut is declared and the sending model is tested. Production Developer
ID signing/notarization is not validated by a local ad-hoc signature. Conversations/drafts remain
session-only, request history remains a bounded snapshot, and multi-window support remains outside
the current product. These are recorded limits, not open regressions from this remediation.

No deployment, credential copying, global configuration changes, commits or pushes were performed.
