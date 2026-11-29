# Authority contract fixtures

These fixtures are sanitized, source-derived compatibility vectors, not live captures.

- `authority_tool_capabilities.json` mirrors the static tool capabilities in `Sources/AgentSurface/PolicyEngine.swift`, with the Rust desktop-only `list_bookmarks` extension. A test compares every map entry against the Rust policy implementation so a Swift catalog edit makes drift visible.
- `authority_grant_readonly.json` records the exact `SessionGrant.readOnly` Codable shape/raw values from `Sources/AgentSurface/SessionGrant.swift`.
- `authority_policy_cases.json` records selected decisions and exact reason strings from `PolicyEngine.swift`, including the custom decision wire representation.
- `authority_digest_vectors.json` applies the exact domain-separated SHA-256 input defined by `AuditLog.swift` and the sorting/separation behaviors asserted in `Tests/AgentSurfaceTests/AuditLogTests.swift`.

No provider, browser, personal profile, or live session data is included.

## Tool descriptor catalogue

`catalog.json` is generated from `ToolCatalog.all` in `Sources/AgentSurface/ToolCatalog.swift` by
`generate_catalog.py`. It preserves source order, descriptor title/summary, the exact serialized
input schema, and `returnsPageContent`; the fixture records the source SHA-256 and count. Run
`python3 rust/crab-agent/tests/fixtures/generate_catalog.py --check` to verify it is current.

The `read-*.json` files are minimal expected projections for the five Rust read tools. The Rust
contract test checks those fields against actual result envelopes built from a disposable v7 model
and a synthetic CEF observation; these contain no live browser data.
