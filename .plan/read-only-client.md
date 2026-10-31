# Read-only second client — design note (I3)

Status: **built 2026-10-31.** Source: FIELD-NOTES-6 N5 — a durable `crab repl` holds the single
client slot, so `crab exec capabilities`, `list_tabs` or `get_cooperation` are refused exactly when
someone needs them to diagnose the session, and `--reclaim` would kill the session being diagnosed.

Built as the recommended second socket: `agent.sock.read`, published as `readOnlySocketPath`, one
observer, fixed to `SessionGrant.observer` (`read:sidebar` + `read:page`). `crab exec --read-only`
and `crab repl --read-only` attach there; `crab status` names it as `reader:`. The writer's accept
path and one-writer rule are unchanged, and an observer never merges approvals. Live evidence:
a reader listed tabs while a writer repl held the slot; `open_tab` was denied with
`needs 'act:tabs(own)'`; status named both; a reader alone was healthy (`doctor` 0); killing the
writer left the reader working. The whole walk is `scripts/read-only-smoke.sh`, which prints
`READ-ONLY OBSERVER PASSED` against a bundle.

## The property to preserve

One **writer**. One session owns the tabs, one capability grant, one audit trail, no second agent
racing a click. The single-client rule is not an implementation accident; it is what makes
`audit.jsonl` answer "who did this" without ambiguity.

A read-only client may therefore:

- call `read:*` tools only (`list_tabs`, `get_tab`, `get_page_text`, `list_frames`, `get_field`,
  `get_cooperation`, `capabilities`, `list_*`, `get_person_turns`);
- never call `act:*`, `ask_user`, `submit_work`, `select_page_session`, or a verb that mutates a tab,
  space, profile or work item;
- see only the agent profile, exactly like the writer;
- be audited on every call, with `read_only: true` in the session record and the status sidecar.

## Recommended shape: a second socket

Publish `agent-read.sock` beside `agent.sock` in `agent-surface.json` and `agent-status.json`.

- Same `0600` mode, same directory, same process.
- The host already accepts on one `UnixSocketChannel`; a second listener can reuse the same accept
  loop and create a session with a fixed read-only grant.
- The writer socket keeps its current one-client rule unchanged — this is the smallest change at the
  boundary.
- `crab exec --read-only` and `crab status` use it; `crab-mcp` keeps the write socket.
- The status sidecar gains `readOnlyClients` (name, pid, connected time, last request), so
  `crab status` can name both the writer and the readers.

Rejected alternative: multiplexing the existing socket. It requires the accept path to admit a
second connection before the handshake, which is the exact place the current refusal is simple and
auditable. The second socket costs one path and keeps "one writer" a property of the socket, not of
a flag a client sends.

## Tests that must exist before it ships

**Status:** 1 is `PolicyEngineTests.testObserverGrantCannotCallAnyMutatingTool` and
`…StillAllowsTheReadsItExistsFor`; 2–5 were exercised live against a scratch bundle on 2026-10-31
(writer + reader, status naming both, reader-only healthy, writer killed while the reader stayed).

1. A read-only session is refused every mutating tool **before dispatch** (policy test over the
   catalogue, not a UI check).
2. The writer and the reader can be connected at the same time; the writer's session id, grant and
   audit lines do not change when the reader attaches or leaves.
3. The reader cannot see a personal-profile tab, cannot select a page session, and cannot answer a
   person turn.
4. Killing the reader leaves the writer connected; killing the writer frees both.
5. `crab status` names both, and `crab doctor` exit codes stay `0/1/2/3` (a reader alone is not
   "contended").
6. The read socket is `0600`, absent from the audit's secret-bearing fields, and removed on quit.

## Stop-condition

If the read-only path cannot be proven to refuse every mutating tool before dispatch, do not ship it.
The field note asks for diagnosis, not a second writer.
