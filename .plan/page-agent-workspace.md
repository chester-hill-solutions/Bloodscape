# Page requests and unified work panel

User: "Go" on building page-to-agent requests and one work panel. This supersedes the older
reconciliation R2/R6 separation of conversation and review presentation. Conversation stays
session-only; reviewed work retains its existing durable store. No model is bundled.

- [x] Add session-scoped request/reply types and MCP pull/answer delivery with a best-effort nudge.
- [x] Add selection and page context-menu entry points with explicit context preview and consent.
- [x] Build one person-opened side panel for conversation, questions, activity, and work review.
- [x] Handle follow-up, cancel, disconnect, timeout, and incompatible/unresponsive clients honestly.
- [x] Verify authority/provenance, both transports, controller flow, and the packaged CEF app.

Rules: sending page context does not share a tab or mint a capability. Agent replies never open
the panel, reveal a tab, or change focus. Source text and answers are labelled separately. The
existing sharing, takeover, pause, and durable review rules remain in force. Automated checks
are the final validation path, following the user's prior instruction.


## Verification

- `./scripts/check.sh` passed every gate: 1,124 tests (692 XCTest + 432 Swift Testing).
  The 39 added tests cover consent, size bounds, unread answers, expiry, follow-up, privacy,
  controller context preservation, native context menus, real point reads, both transports,
  session isolation, teardown, targeted notifications, audit privacy and nested wire-size limits.
- `CRAB_CONFIGURATION=debug ./scripts/bundle.sh` rebuilt `dist/CrabScape.app` with both agent
  clients and passed deep strict signature verification.
- `python3 spike/tools/coop-handoff-probe.py` passed against that final bundle. The real renderer
  reported a selection, an external MCP peer pulled it and answered, a correction preserved the
  same source/conversation, and keeping the reply added durable review work. A real element point
  read retained its document handle. Existing sharing, takeover, fresh-read handback, person
  submission, background form adoption and pause enforcement also passed.
- Evidence: `/private/tmp/crab-coop-handoff-r393txgd/cooperation-smoke.json`, with app log in the
  same directory. The runner stopped its disposable app, client and local fixture.
- Visual inspection was skipped as previously requested. Native menu presentation is covered by
  structural tests; point lookup and controller request delivery are covered by real CEF checks.
- Reopen the development app and reconnect the agent client to load the 43-tool catalogue.
  Delivery follows the connection: a session is subscribed on the transport it connected on (the
  `crab-mcp` socket or its HTTP event stream), so no separate "start listening" step is needed. The
  notification carries only a turn id, and the pull tools remain authoritative for content. The
  browser performs no inference and cannot make a client that ignores notifications answer.
