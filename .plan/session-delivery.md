# A connected session is a listening session

Person: *"We shouldn't have to go back to the agent session and ask it to listen to events. When we
have a connected agent session, that should mean it is listening for events."* Agreed, and implemented.

## What was wrong

Three separate facts were being treated as one, and only the third counted:

1. **Connected** — the transport had a live session (`initialize` had run; `AgentSessionRegistry`
   held it).
2. **Subscribed** — an event destination existed (`GET /mcp` SSE stream, or nothing for stdio).
3. **Listening (UI)** — a successful `get_person_turns` within 30 seconds.

So an agent could be connected and still receive no events (every stdio client), and the person's only
route was to paste **Copy pickup instructions** into the agent and ask it to poll. The readiness model
even said so: *"Being connected alone is not evidence of request pickup."*

## What changed

- **Delivery is session-keyed, not stream-keyed.** `AgentEventBroadcaster` holds one sink per session:
  an `HTTPEventStream` or a `UnixSocketChannel`. Subscription happens where the session opens — at
  `initialize` for a stdio socket, at `GET /mcp` for an HTTP stream.
- **Framing follows the transport.** One SSE frame on loopback; one newline-delimited JSON-RPC
  notification on the socket. The person-turn nudge uses the same path, so the old "stdio or SSE?"
  branch in `personTurnQueued` is gone.
- **Events route per session by profile.** `agentEvent` asks the registry which live sessions belong to
  the event's profile and delivers to those. Previously it broadcast to every attached stream.
- **Connection is listening.** `AgentReadinessModel.isListening == isConnected`. `lastPollAt` stays as
  history. Setup's middle step is **Request delivery**, completed by the connection; the pickup
  instruction copy action, the "waiting for pickup" task state and their recovery copy are removed.
- **The socket is a safe writer.** `UnixSocketChannel.send` is serialised, so a notification and a tool
  response cannot interleave two partial JSON lines.
- **Tier-2 teardown is narrower.** Stopping the HTTP listener closes streams only; a connected stdio
  session keeps its channel.

## Residual limits, stated rather than hidden

- The nudge carries only a turn id (content stays behind the pull tools), so an agent still calls
  `get_person_turns` to read the request. That is a content rule, not a listening step.
- Streamable HTTP carries server messages on `GET /mcp`; a client that never opens the stream has not
  finished connecting.
- A connected client that ignores notifications can still miss an event. The browser can say it
  delivered over the connection; it cannot say the agent attended to it.

## Verification

- `swift build` — clean.
- Targeted `swift test` — 119 tests passed across readiness, setup, task status, event
  framing/routing, person turns and the HTTP transport, including the two new end-to-end stdio tests.
- `./scripts/check.sh` — **ALL GATES PASSED**, 1,468 tests; README's documented count updated to match.

Two notes from the run: a first full pass reported two transient issues under load and was green on
rerun. And `AgentVerbSurfaceTests.testEveryMutationToolHasAVerb` was red because the in-flight
`screenshot` tool (not part of this change) is a read-only tool in the `acting` catalogue; it is now
listed with `get_page_text` as a non-mutation.
