# Cooperation build

The current user request authorizes implementing the six priorities from the conversation.
Existing no-ambush and module boundaries remain in force. Explicit, person-initiated tab sharing
extends the old own-profile-only rule with revocable, session-specific authority. Sharing never
grants profile-wide access. Release notarization still requires the owner's signing credentials.

- [x] Close JavaScript navigation bypass; stop both transports; carry session identity to the controller.
- [x] Add explicit tab sharing, takeover, browser-enforced pause, stale-call rejection, and fresh-read resume.
- [x] Add reliable page input and meaningful actionability checks, including Unicode and field replacement.
- [x] Add durable work results and a person-opened review surface.
- [x] Offer opt-in persistent agent authentication in storage separate from the personal profile.
- [x] Add guided connection, safe release packaging support, and website permission decisions.
- [x] Run focused tests, full gates, and the cooperation flow in a real isolated CEF browser.

Implementation and automated development-build verification are complete. Distribution validation remains dependent on the publisher's signing credentials.

## Verification

- 1,085 tests passed (692 XCTest + 393 Swift Testing), including transport teardown races,
  selected-tab authority, takeover during renderer waits, fresh-read resume, document replacement,
  immutable review, version/feed validation, and isolated profile failure.
- Twelve real CEF cases passed with CDP and HTTP listeners off: exact Unicode including emoji,
  combining marks and CJK; repeated insertion lifetime; replacement/clear; protected targets;
  trusted click; Enter; scrolling; JavaScript denial; stale document handles.
- Restart proof passed: a fixture HttpOnly cookie was committed only under `support/crab-agent`,
  the personal `Default/Cookies` store contained no fixture cookie, and both cookie and retained
  work/tab survived a process restart. The original SDK's nested path and synchronous profile
  startup both failed this test; the pinned vendor patches correct them.
- Native UI verification was skipped at the user's request after the locked Mac blocked it.
- Actual Developer ID signing/notarization remains blocked by zero valid signing identities.
  The release preflight fails before building in that state. Update checking is implemented;
  a publisher must configure the HTTPS feed. Installation is person-controlled.
- Final `./scripts/check.sh` passed all gates. `CRAB_CONFIGURATION=debug ./scripts/bundle.sh`
  produced `dist/CrabScape.app`, embedded both `crab` and `crab-mcp`, and passed deep strict
  signature verification. The twelve renderer cases were rerun successfully against that bundle.
- `python3 spike/tools/coop-handoff-probe.py` passed the full real-CEF cooperation flow: explicit
  selected-tab sharing, Unicode fill, stale writer refusal, person correction, fresh-read handback,
  review without restored writes, person submission, preserved background form adoption, pause
  enforcement, and readable paused status. Browser, stable view, document generation and draft
  all survived handoff. Evidence: `/private/tmp/crab-coop-handoff-gr6feisn/cooperation-smoke.json`.
- Automated fixtures and disposable browser processes were stopped. Visual UI inspection was
  omitted as requested; the automated integration probe operated the actual controller and CEF DOM.
