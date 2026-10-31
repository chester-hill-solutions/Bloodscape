# Field notes 7 — reconciliation (2026-10-31)

Source: [FIELD-NOTES-7.md](../FIELD-NOTES-7.md), explicitly supplied during the UI simplification pass.
The notes describe a real session using CDP while an external relay held the writer slot.

| Finding | Current status / next action |
|---|---|
| N1 unseen new CDP page; N2 CDP tabs become separate windows | Open. Reproduce raw `Target.createTarget`/`/json/new` against a disposable current bundle, separately from the app-managed `open_tab` route. Design an explicit person-facing reveal/login handoff. Automatic foregrounding of background agent tabs would conflict with the existing no-ambush rule; no unreviewed activation behavior is added here. |
| N3 MCP says browser closed instead of naming the holder | Fixed here. The actual bridge now emits the existing sanitized holder/refusal message on stderr and exits 2 for a trustworthy startup contention. No retries, reclaim, second writer or protocol changes. |
| N4 KeepAlive relay retakes the slot | External service/lifecycle issue remains. The one-writer policy and explicit `crab doctor --reclaim` confirmation remain. This work does not stop or disable the person's relay/services. Arbitration between two acting hosts is a separate product decision; the existing read-only observer remains available. |
| N5 status/discovery gaps | `crab status [--json]` and the read-only observer were already built before these notes. Status reads this app's discovery/status files and reports health/holder/CDP without taking a socket. The field session's “still unbuilt” claim does not match current source. Current-bundle discoverability remains a delivery concern. |

## N3 diagnosis and evidence

A real `AgentSurfaceHost`, an initialized `crab repl` holder and a separate actual `crab-mcp` process
reproduce the reported string with exit 0, while stdin remains open. Initial testing with a buffered
handshake also exposed an immediate-close startup race. Ranked checks: unconditional bridge close
formatting; stale holder state; callbacks installed after the read source starts. The status sidecar
already names the correct peer. No extra logging was necessary: the existing diagnostic is emitted
unconditionally by the proxy close callback, while CLI already has the holder formatter.

The fix reuses that formatter only before the first forwarded response, validates the same host
PID/start and socket plus a different live peer, and installs callbacks before resuming the queue.
Three real-process regressions cover held-slot naming, buffered startup input and a stale same-PID
status from another launch. All pass; stderr is separate from the protocol stream.
Reproduction: `/private/tmp/crab-mcp-refusal-red-2.log`; fixed checks:
`/private/tmp/crab-mcp-refusal-green.log`, `/private/tmp/crab-mcp-refusal-guard-check.log`.
The first exploratory buffered reproduction exited on SIGPIPE rather than the reported message;
the no-handshake minimization reproduced the exact note, and buffered startup now also passes.

The UI work removes duplicate task helpers and repeated instructional copy while preserving consent,
source/revision, recovery, history and tab authority. Its guarded direct baseline/final score is
61.42→73.42 with no viewport regression; [ledger](../hillclimb/workspace-guarded-ledger.md).
Final full-suite/native results are appended there after verification.


Final checks:1,733 tests pass (801 XCTest+932 Swift Testing); preview signature verified; native
cooperation/restore passes on retry. The first native run exceeded the unchanged quit deadline,
reproducing an already tracked intermittent shutdown symptom; it remains open, with improved
sampling diagnostics. See the guarded ledger for both runs rather than interpreting the retry as
an engine fix.
