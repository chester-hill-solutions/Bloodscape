# MCP Events: assigned-agent messages and explicit handoffs

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Integration specification and evidence. The canonical plan records remaining hosted/live acceptance and scheduling; implemented local/container work is not requeued.

User decisions (2026-11-11): implement the linked OpenAI MCP Events integration;
start with messages to an assigned agent, with handoffs explicitly included;
add hosted notifications while keeping browser control local.

Source: [OpenAI MCP Events](https://developers.openai.com/plugins/build/mcp-events).
The existing stdio/SSE notifications do not implement this webhook integration.

## Contract

The hosted relay is a notification service. It cannot navigate, read a live page,
type, grant permission, or lend a tab. Local authority and fresh-read requirements
remain enforced by the browser. An event never grants browser authority.

Use stable remote inbox identities, separate from ephemeral local transport IDs.
The person explicitly binds an agent session to an inbox; a disconnect ends that
binding. Subscriptions remain stored at the relay across restarts, and only an
authenticated owner of that inbox may create, refresh or remove them.

First event names: `person_turn.created` and `handoff.created`. Messages target
their exact assigned session. Handoffs explicitly identify share, resume,
handback, takeover and revocation; unresolved recipients are never broadcast.
Event payloads carry stable identifiers, not page text, credentials or browser
authority. Clients use existing authorized local tools to pull current context;
a hosted connection alone cannot read it. Delivery is opt-in and asynchronous.

## Work and ownership

The parent owns contracts, integration, independent review and acceptance. Bounded
implementation and tests go to persistent `gpt-6-luna` workers at medium effort.
Separate service files and native browser seams permit independent work; shared
files are sequenced. Existing dirty product changes must be preserved.

| ID | Deliverable | Depends on | Acceptance |
|---|---|---|---|
| MCE-01 | Typed, recipient-scoped message/handoff notices from current browser flows; existing local notifications retained. | — | Exact recipient only, no page/context content, no notice for failed/no-op handoffs, no permission change. |
| MCE-02 | Hosted inbox identity/authentication and durable subscription/delivery storage. | Owner contract | Restart preserves granted subscriptions; auth and publisher credentials are separate; revocation stops delivery. |
| MCE-03 | Event discovery, subscribe/refresh/unsubscribe and signed callback verification. | MCE-02 | Canonical idempotent identities, validated filters/secret/TTL, verified public HTTPS callback, no accidental event advertisement before support exists. |
| MCE-04 | Signed delivery, retry, rotation, expiration and cancellation. | MCE-02/03 | Exact signed bytes, stable IDs across retries, bounded queue, no retries on 410/413, no redirect/private-address or DNS-rebinding path. |
| MCE-05 | Explicit local inbox binding and outbound-only browser publisher. | MCE-01/02 | Only bound live recipient emits; no remote browser commands; disconnect drops pending authority. |
| MCE-06 | Integration tests, deployment artifact, plugin setup and live subscription lifecycle. | MCE-01–05 | Local tests pass, hosted configuration reviewed, real ChatGPT verification/delivery/unsubscribe tested when connection is available. |

Implementation record:

* MCE-01: typed notices and five handoff transition kinds are implemented. Exact-session routing, no-op suppression, ID-only payloads, existing person-turn notifications and disconnect notices pass three focused native tests. A fixture stall was traced to searching escaped JSON as raw text; bounded parsed-message waits fixed it.
* MCE-02–04: standalone Node relay uses the official MCP SDK's OAuth routes, one-use inbox pairing, stable inbox identities, separate publisher credentials, encrypted signing keys and durable SQLite state. Its event API, verification, signed delivery, refresh/revocation races, retention and public-address HTTPS pinning are implemented.
* Hosted local checks: 48 tests pass, including real loopback HTTP OAuth/MCP routes with an injected webhook receiver, publisher consent status and retryable queue pressure. No external webhook or ChatGPT wake-up is claimed. Source fingerprints are in `services/mcp-events-relay/evidence.json`.
* MCE-05: the opt-in native publisher, private per-session binding file and setup helper are integrated. Nine combined native tests and four helper tests pass. Session close cancels pending work; re-binding generates a fresh binding identity so old retries cannot resume. No binding or credential has been installed in the person's real browser.
* MCE-06: the pinned Node container passes all 48 tests on Linux. Its local runtime check verifies health, OAuth discovery, unauthenticated MCP rejection, application UID 1000, inbox persistence across restart and graceful shutdown, using a disposable volume that is then removed (`container-evidence.json`). The plugin renderer produces OAuth DCR configuration from the eventual HTTPS origin. The connected Railway account has no existing Crab project. No hosted service has been created or published; real ChatGPT verification/delivery/unsubscribe remains open.

Deployment remains the final reviewable step, after code and checks. The Railway deployment tool requires an explicit deployment confirmation; request it only once the full artifact is ready.

## Evidence and remaining gates

The Rune prototype batch is documented separately in
`spike/rune-cef/README.md` and `.plan/basic-browser-validation.md`. Its full
75-case browser gate remains open. This event bridge does not authorize a UI
migration or relax browser permissions.

Backout: disable local publishing/bindings and revoke the relay inbox, then stop
the standalone service. Existing local MCP tools and notifications remain usable.
