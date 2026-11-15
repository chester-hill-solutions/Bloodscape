# Rust workspace

This is the foundation of the Swift-free replacement described in
[`MASTER-PLAN.md`](../MASTER-PLAN.md). It currently contains:

- `crab-protocol`: MCP request/response handling and compatible tool, evidence,
  provenance and session-grant wire models; the 69-tool name fixture is checked.
- `crab-state`: typed v7 workspace topology, tab/selection reducers and an address
  resolver, preserving unported fields; an atomic file store with writer locking,
  deliberate recovery and private projection. Unsupported schemas are refused.
- `crab-cef`: pinned CEF bindings and a Rust-owned macOS application, native
  browser host, helper entry point, event pump and explicit close/shutdown path.
  Native hosting is enabled by the `native-host` feature.

## V25 private-profile and authentication preview

The current review candidate is V25, packaged with `--private-profiles` (which
includes the persistent A/B spaces). Its live checks verified session-only
Private cookie, localStorage, and auth-cache sharing. Closing its last tab
retired the context; reopening cleared those values and required sign-in again.
Restart created a fresh private identity, blank tab, and draft; A/B markers persisted. Native
Basic-auth review handled nine exact request IDs: success and new-tab sharing in
A; default Cancel in B; rejection and retry with a cleared form; Tab/Return
submission; Escape cancellation; delayed B arrivals without stealing A draft
focus; and navigation or captured-tab-close cancellation. V25 also passed two
clean exits with zero owned CEF processes and an unlocked workspace writer.

The native auth queue is nonblocking on CEF's IO thread and resolves each
request once, fenced by browser, profile, and document. Credentials remain in
secure transient fields and are not logged or persisted. The run covers fixed
loopback Basic credentials only; proxy/Digest, real providers, keychain and
broader privacy guarantees remain open. The 45-case fixture and 170 Rust tests
(141 workspace plus 29 consumer) are recorded in the [V25 auth/private
receipt](../spike/rune-cef/rust-auth-private-validation.json). The review copy
is left open; the clean-exit checks were separate runs.

`--private-profiles` retains persistent A/B and adds an in-memory Private
profile. It does not qualify mixed agent/profile mode, IME, VoiceOver, real
profiles, full Swift-free product cutover, or the remaining browser gate. Send
and Snip are unavailable. `MASTER-PLAN.md` remains the sole active execution
queue. Historical “left open” notes below describe their receipt-time state.

### Historical V23 two-profile preview

V23 verified A-red/B-blue persistence, background permission badges without
moving draft focus, profile-scoped downloads, cross-profile quit with
Review→Stay, and last-tab close while the peer profile survived. Its receipt is
[here](../spike/rune-cef/rust-profile-validation.json); it records 135 workspace
and 24 consumer tests plus 43 fixture cases. V25 extends this preview with the
private profile and auth review.

### Historical V11 native shell baseline

The V11 native-shell baseline passed 61 foundation tests (21 CEF,
12 protocol, 28 state) and 10 consumer tests. Bounded live checks cover
native Review for alert/confirm/prompt dialogs, request-ID matching, Stay/Leave
and serial quit, native titlebar close interception, merged Chromium/Rune
accessibility, concealed-tab hit testing, the atomic v7 store, and its own
disposable single-profile topology. V11 also passed clean quit and same-build restore with item IDs 8 and
12, distinct URLs, and item 12 active; the audit observed zero owned processes
twice. See the [native flow receipt](../spike/rune-cef/rust-native-flows-validation.json).
At capture time, the V11 review preview remained open; V17 was a separate journey candidate.
Unicode paste passed; full IME and VoiceOver
acceptance remain open. This does not promote any ledger gate: real profiles,
keychain behavior, full Swift-free product cutover and remaining migration work
are still open. Send and Snip are unavailable in the preview.

## Historical V17 own-tab journey preview

The pagination mutation token tracks child and text changes; attribute/CSS-only
changes do not advance it.

The opt-in Rune candidate is packaged with
`spike/rune-cef/package-rust-browser.py --agent-journey`. Eleven tools execute
while all 69 catalog descriptors remain discoverable: `capabilities`, six
browser-state reads, and `open_tab`, `navigate`, `wait_for_navigation`, and
`get_page_text`. It uses a dedicated disposable nonprivate profile and
connection-owned tabs. New tabs stay in the background; navigation refuses the
foreground tab. Page text uses one fixed script on the top document and returns
plain text only: 8 KiB default, 32 KiB maximum. Pagination uses a mutation-
generation token that observes child/text changes, not attribute- or CSS-only
changes. Document identity and session ownership are rechecked.
Child frames, arbitrary JavaScript, and `content_quiet` waits are unavailable.
Disconnect cancels pending work and unclaims tabs without closing them.

The V17 actual-CEF MCP verifier completed once with 45 requests, one
abandoned/canceled read, and 42 audit events. A separate same-build GUI launch
verified native Find: three matches, Next 1→2, Shift-Return 2→1, no-match, and
Escape restoring the draft and native keyboard input. The V16 background-open
focus regression is fixed: CEF `on_set_focus` rejects hidden/new browser focus,
and Find retains focus while opening background tabs A and B. The MCP verifier
quit with zero owned processes and removed the socket, discovery record, and
private parent directory; the separate screenshot launch was left open. No
page markers appeared in runtime, CEF, or audit logs.

The Rust suites pass 126 tests (113 workspace, 13 consumer; 38 CEF tests, with
the nested child probe counted once). See the final
[V17 journey receipt](../spike/rune-cef/rust-agent-journey-validation.json).
V14-V16 Find focus failures are historical iterations. This evidence is bounded
and does not claim full migration or promote a ledger gate. `MASTER-PLAN.md` is
the sole active execution queue.

## Historical V20 native permission and download services

The V20 actual-CEF run completed 45 MCP requests plus one abandoned read and
recorded 42 audit events. Quiet permission arrival and Escape preserved the
message draft. Direct-click geolocation Deny passed in a separate same-binary
session;
fake camera Allow produced one video track, and Stop reduced it to zero. No real
hardware capture or OS permission grant was tested. Four required downloads
completed with matching bytes. Explicit cancel, tab cancel, and window quit each
ended as CEF-canceled with successful private partial cleanup; interruption
reason 38 also cleaned its partial directory. A slow completed download kept
its bytes after close review opened. Final quit reported zero owned
CEF instances. The journey still executes eleven tools with all 69 catalog
entries discoverable.

The V20 suite had 142 tests (129 workspace, including 54 CEF; 13 consumer).
See the [native services receipt](../spike/rune-cef/rust-native-services-validation.json).
V18's diagnostic is preserved; V19 was not launched after a format-only
failure. Return activation and Tab containment failed at V20; the subsequent
[V21 keyboard receipt](../spike/rune-cef/rust-keyboard-validation.json) records
the bounded keyboard pass. IME, VoiceOver, narrow-layout, real
hardware/OS grants, profile/authentication, Open/Reveal, persisted history, and
complete Swift-free product cutover remain unverified. The V17 preview was open at V20 capture and was subsequently closed during cleanup. `MASTER-PLAN.md` remains
the sole active execution queue.

### Historical V12/V13 read-only endpoint

V12 and V13 used the separate `--agent-read` surface; its receipt remains at
[`rust-agent-read-validation.json`](../spike/rune-cef/rust-agent-read-validation.json).
Those runs verified only the read-only endpoint, not the current own-tab
journey slice.

The checked local toolchain is cached with the Rune spike. From the repository
root, use:

```sh
export CARGO_HOME="$PWD/spike/rune-cef/.cache/cargo"
export RUSTUP_HOME="$PWD/spike/rune-cef/.cache/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
export RUSTUP_TOOLCHAIN=1.99.1
rustc --version
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo check --manifest-path rust/Cargo.toml --workspace --all-features --all-targets --locked --offline
cargo test --manifest-path rust/Cargo.toml --workspace --all-features --locked --offline
```

The wire fixtures are derived from `Tests/AgentSurfaceTests/MCPProtocolTests.swift`;
their sanitized test-input provenance is recorded beside them. The tool-name
fixture is copied from `Tests/AgentSurfaceTests/Fixtures/tool-name-contract.txt`
and tests compare the two files byte-for-byte. Neither fixture is a live capture.
Tool and grant fixtures are source-derived sanitized Codable shapes; fixture
provenance and generation limits are recorded in `crab-protocol/tests/fixtures/README.md`.

## Historical V21 native keyboard acceptance

The [keyboard receipt](../spike/rune-cef/rust-keyboard-validation.json) records
trusted Return/Space activation and Tab/Shift-Tab cycling within native reviews.
Permission denial, simulated media, download Keep/Stop, captured-tab close and
window quit pass with confirmed cancellation cleanup. The 16 consumer tests
pass; unchanged core sources retain 129 passing tests (145 total). Broader
IME, VoiceOver and keyboard stress remain open. Current scheduling lives only
in `MASTER-PLAN.md`.
