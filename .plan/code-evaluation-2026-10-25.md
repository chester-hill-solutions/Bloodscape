# Current code evaluation

Follow-up: the findings below describe the original evaluated snapshot. Remediation and its new
regression evidence are tracked in [reliability-remediation.md](reliability-remediation.md).

User: "Test it, and do another evaluation on code."

Evaluate the entire current working tree, including untracked source and tests. Git HEAD is
`c97a50dbae11ddba2cc31a243317345de14ace56`; the implemented product is uncommitted work above it.
Preserve that work. This pass tests and reports concrete defects; no new product feature is planned.

- [x] Run the complete build, tests, engine seam and no-ambush gates.
- [x] Run the packaged real-renderer cooperation and native input checks.
- [x] Exercise request, revision and reconnect with the authenticated client when available.
- [x] Independently evaluate request/draft state, transport/sharing security, and browser integration.
- [x] Reproduce candidate defects and distinguish confirmed problems from intentional limits.
- [x] Report ranked findings, verification evidence, and the next work to prioritize.

Use automated checks, following the user's existing preference. Do not use computer-use tools or
ask to unlock the Mac. Model integration uses only the existing bounded disposable fixture and
CLI-managed authentication; no credentials or global configuration are read or changed.

## Assessment

The ordinary cooperation flow works against real CEF and an authenticated external agent. The
existing suite is green, but additional diagnostic cases exposed two high-priority defects and
six medium-priority defects. Startup data loss and revocation must be addressed before release.
This evaluation changed no product implementation. Finding status is tracked in the follow-up.

## Confirmed defects

### E1 — P1: startup overwrites durable work or an unreadable workspace

`Sources/Features/BrowserController.swift:2651–2661,2689`.

With **Reopen tabs from last session** disabled, startup skips loading the whole workspace and
immediately saves an empty bootstrap workspace. A kept answer disappears from both memory and
disk. Separately, `try? store.load()` swallows a future schema refusal and startup overwrites the
original file. Both paths were reproduced through `BrowserController.make` with disposable files.

Existing storage tests check the store's refusal in isolation; startup bypasses that protection.
Load durable work independently of tab restoration, and preserve original bytes after a load error.

### E2 — P1: stopping sharing can restore agent control after takeover

`Sources/Features/BrowserController.swift:2182–2184,2304–2311`.

For an agent-profile tab: share it, take over, then stop sharing. Removing the shared record drops
the takeover gate, and normal agent-profile authority becomes available again. A new `navigate`
authorization succeeds and an actual controller navigation is delivered. Both were reproduced.
Existing coverage exercises personal shared tabs, which do not have this default authority path.

Keep person control independent of the shared grant and check it in every agent read/write path.

### E3 — P2: site permissions cross personal profiles

`Sources/Features/BrowserController.swift:2476–2479`.

Every ordinary profile uses the permission key `personal`. Allow camera for an origin in profile A;
the same origin in distinct profile B returns `.grant` without another decision. The diagnostic
expected `.prompt` and received `.grant`. Origin and agent-profile tests miss two personal profiles.

Use a durable per-profile permission identity and migrate existing decisions conservatively.

### E4 — P2: the final selector probe ignores revocation

`Sources/Features/BrowserController.swift:3142–3153`.

The normal loop revalidates authority after a renderer read; the final timeout probe does not.
After a first probe consumes a short deadline, taking over during the final probe still returns
the protected handle, role, and box. A fake-engine callback reproduced this exact branch.

Recheck cancellation and authority after the final await and before returning any cached evidence.

### E5 — P2: a valid work list disconnects the bundled client

`Sources/AgentSurface/AgentSurfaceHost.swift:932–938`; receive cap at
`Sources/AgentSurface/UnixSocketChannel.swift:32,128–133`.

In the packaged app, 150 valid submissions with 32 KiB summaries succeeded through `crab-mcp`.
Calling `list_work` then returned EOF: its uncapped response exceeded the client's 4 MiB receive
limit. The proxy exited instead of delivering a result. The store allows up to 500 records.

Add pagination and an encoded response budget, including the nested JSON wrappers.

### E6 — P2: retrying a passage revision loses its target

`Sources/Features/BrowserPersonTurns.swift:90–96`; `PersonTurnModel.swift:251–253`.

Cancel a selected-passage revision, then choose **Retry draft**. Ordinary `followUp` clears the
revision; retry copies the replacement instruction into an ordinary full-answer request. The
diagnostic recovered `draftRevision == nil` instead of the original quote/range/base reference.

Restore canonical revision metadata for a retry; refuse explicitly if its base is stale or gone.

### E7 — P2: history-inclusive polling can starve new requests

`Sources/Features/PersonTurnModel.swift:185–187`.

With six answered rows followed by one pending request, repeated `includeAnswered:true,limit:6`
pulls return the same answered prefix. The pending request is never delivered in that mode.
There is no cursor. Three repeated pulls reproduced the starvation; default pending-only polling
works and is why the normal live client check passes.

Prioritize waiting requests and provide a cursor for bounded history retrieval.

### E8 — P2: a delayed page preview can override a newer address-bar edit

`Sources/Features/BrowserPersonTurns.swift:164–182`.

Start a deferred page read, focus the address bar and type, then complete the read. Its intent guard
ignores `omniboxFocusRequest`, so it prepares a new thread and requests composer focus. The diagnostic
observed `composerFocusRequest` advance from 1 to 2 after the newer address-bar action.

Track newer person focus intent, including address bar and other person-opened editors.

## Additional source findings needing dedicated renderer checks

- **Popup lifecycle:** `Sources/CefEngine/CefEngineTab.swift:1002–1006` opens a managed tab, then
  returns legacy `.allow`. The SDK maps that to `.allowNativePopup`, permitting a second unmanaged
  popup. Its shared client's close callback calls the original wrapper's `handleBeforeClose`
  (`Vendor/CefSwift/Sources/CefKit/BrowserClient.swift:102–106`). The duplicate/parent-close outcome
  has not been exercised live in this pass.
- **Navigation before creation completes:** persistent profiles can return a pending wrapper at
  `Vendor/CefSwift/Sources/CefKit/CefBrowser.swift:345–359`. An immediate `load(B)` calls
  `withMainFrame`, which returns while `raw == nil` (`:68–73,245–248`), with no queued navigation.
  A synchronous create-at-A/load-B renderer regression is still needed.
- **Audit privacy:** prefix-only ID validation (`Sources/AgentSurface/ToolCatalog.swift:768–769`)
  permits fabricated IDs containing raw prose. `AgentSurfaceHost.swift:840–841` records supplied
  ID values verbatim, including failed lookups. This undermines the app-assigned-ID assumption;
  a targeted audit-log reproduction is still needed.

These are code-path findings, separate from the executed reproductions above. Non-default zoom,
native popup interaction, production signing and manual visual layout remain outside the passed
automated scenarios. Session-only conversations and missing multi-window support are intentional
current limits, not counted as defects.

## Verification and retained evidence

- Full gate: **1,190 existing tests pass** (697 XCTest + 493 Swift Testing), engine/terminal seams,
  no-ambush gate plus planted-fixture self-test, documented count. Logs:
  `/private/tmp/crab-evaluation-check.log` and `/private/tmp/crab-evaluation-final-check.log`.
- Deterministic packaged cooperation probe: **17/17** steps passed. Evidence:
  `/private/tmp/crab-coop-handoff-jwk_frhm/cooperation-smoke.json`.
- Authenticated Codex client: **17/17** steps passed, including sourced answer, passage revision,
  disconnect, retained draft and explicit reconnect. Evidence:
  `/private/tmp/crab-coop-handoff-fabrd4s0/cooperation-smoke.json`. Authentication stayed CLI-managed;
  the client used ephemeral read-only execution and only the two request tools.
- Packaged native input: **12/12** cases passed, including repeated Unicode, real clicks/keys/wheel,
  actionability rejection, dangerous navigation refusal and document-bound handles. Log:
  `/private/tmp/crab-eval-native-ql52rnnd/native-input.log`.
- Additional diagnostic tests: **8/8 intended invariants failed**, confirming E1 (two paths), E2,
  E3, E4, E6, E7 and E8. Log: `/private/tmp/crab-evaluation-regressions.log`. E2 additionally
  delivered navigation: `/private/tmp/crab-evaluation-stop-sharing.log`.
- Diagnostic test source retained at `/private/tmp/crab-evaluation-regression-tests.swift`.
  For the selector case, add a temporary `beforeEvaluationSelectorResponse: (() -> Void)?` fake
  hook and invoke it after `requestedSelectors.append(selector)`. The temporary test file and
  hook were removed from the repository after execution; the original helper was restored.
- E5 real-client proof: `/private/tmp/crab-eval-native-ql52rnnd/list-work-capacity.json`, proxy
  stderr in the same folder. Runner: `/private/tmp/crab-evaluation-engine.py`.
- All app/client/server processes were owned by disposable test runners and cleaned up. Local
  bundle signature verification passed. No CUA/manual inspection, production deployment, credential
  copying, global configuration changes, commits or pushes were performed.

## Recommended order

1. Preserve startup data and make person takeover survive grant removal (E1/E2), with permanent
   regressions from the diagnostic cases.
2. Close permission/async revocation gaps and bound work responses (E3/E4/E5).
3. Repair retry, polling and focus recovery (E6/E7/E8), then add dedicated popup/pending-navigation
   renderer probes before further feature work.
