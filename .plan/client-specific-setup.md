# Client-specific first-task setup

Build on existing observed connection/pickup/reply evidence and consent. The person chooses
their client; that choice changes instructions only, never selects or authenticates a connection.
Copy actions never edit client settings, execute commands, launch inference or share page data.

- [x] Client-specific configuration: Codex TOML, Claude Desktop JSON, Cursor stdio JSON, generic fallback.
- [x] Clear configuration destination, restart and recovery steps; official guide links.
- [x] Preserve the selected client during this browser session and reset copy feedback on change.
- [x] Prepare an actual-page summary question with fresh consent; preserve existing drafts/revisions.
- [x] Configuration/path tests, setup/recovery tests, full gates and separately packaged preview.
- [x] Add Cursor's documented install-confirmation link with a manual fallback.
- [x] Fresh-profile automated real-CEF first-task and local-peer round trip.
- [ ] Visual/native interaction check: computer-use inspection timed out; not claimed verified.
- [x] Authenticated live-client check: after explicit user approval, the bounded Codex check
  passed all 25 packaged checks. Four fixture requests were answered using only the two approved tools.

Representative-user 90% unassisted completion remains a subsequent research target; do not
claim novice-user validation from fixtures or developer inspection. VoiceOver remains off at
the user's request. Preserve the original browser/profile and earlier previews.

Official references checked 2026-10-26:

- https://learn.chatgpt.com/docs/extend/mcp?surface=cli
- https://modelcontextprotocol.io/docs/develop/connect-local-servers
- https://cursor.com/docs/mcp
- https://cursor.com/docs/mcp/install-links

## Implementation

- `AgentSetupClient` describes supported instruction formats, destination, restart, recovery and
  official guides. It makes no claim about a connection's self-reported identity.
- `AgentMCPConfiguration` generates Codex TOML, legacy-compatible Claude/generic JSON and Cursor
  stdio JSON from the same checked bundled bridge and support directory. Shell arguments are quoted
  independently; TOML control characters and quotes are escaped; Cursor base64 query values use
  unreserved percent encoding. Payloads include only command/type and the support-directory env.
- Cursor installation is opened only by following the explicit link and remains subject to Cursor's
  own confirmation. The browser never silently changes another application's configuration.
- `AgentSetupView` offers a client chooser, matching copy controls, recoveries, guide links and
  a first summary/custom question. Copy feedback clears on client change. `CooperationPanel` labels
  live connections separately and uses the existing native keyboard-capable menu control.
- `continueAgentSetup` optionally prepares the summary after an actual page read, with no sending
  or sharing. Newer client choice invalidates pending reads. Existing draft and revision locks win.
- The DEBUG packaged probe exports the actual formats and checks the first summary against real
  rendered page content, preserving the existing read-only request and control-handoff checks.

## Verification and limits

- All **1,366 tests** pass (699 XCTest + 667 Swift Testing), engine/terminal seams, no-ambush and
  documented count gates included. Log: `/private/tmp/crab-client-setup-full.log`.
- Eight new focused cases cover client formats, literal/shell path handling, install-link payload,
  evidence-specific recovery, first-summary consent and newer client intent. Existing draft and
  revision tests also exercise summary preparation without overwriting their work.
- The packaged local probe passed 25 checks, including client format exports and real-CEF first
  summary preparation. It then completes normal request/reply, takeover, fresh-read handback,
  review, observations and background renderer handoff. No live model is needed for this probe.
- Exported formats were parsed locally with TOML/JSON parsers. The shell command round-tripped
  through `shlex` without execution; the Cursor URL decoded to exactly the same server entry.
  Final evidence: `/private/tmp/crab-coop-handoff-61b_92u3/setup-format-validation.json`.
  The final packaged run passed all 25 checks; log: `/private/tmp/crab-client-local-probe.log`.
- Preview: `dist/CrabScape-Connect.app`, debug/ad-hoc signed. Build log:
  `/private/tmp/crab-client-setup-bundle.log`. Earlier previews and the main browser/profile remain intact.
- The attempted visual fixture used its own app ID/profile and was stopped after the inspection
  tool timed out. This does not count as a visual pass. VoiceOver was not enabled.
- After user approval, ran `coop-handoff-probe.py --app dist/CrabScape-Connect.app --real-agent`.
  It exited zero with all 25 checks passing, including sourced selection replies, passage revision,
  explicit reconnect and delivery of the preserved draft. The first summary still required review,
  consent and a separate Send; no extra request was sent by setup.
- The live-client logs contain exactly five completed `get_person_turns` calls and four completed
  `answer_turn` calls. No command, file-change, web-search or other MCP tool calls occurred. All
  four request contexts came from the synthetic `/form` fixture on `127.0.0.1`; no personal
  browsing source was used. The probe and its owned processes stopped after completion.
  Evidence: `/private/tmp/crab-coop-handoff-qbff5uv9/live-client-validation.json`;
  complete log: `/private/tmp/crab-client-real-agent.log`.
- Claude Desktop/Cursor import and fresh-install usability with unfamiliar people remain unverified.
  Do not treat parser tests, local fixtures or the earlier 24/28 expert score as a 90% user-study result.
