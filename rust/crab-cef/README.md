# `crab-cef`

The primary product composition is now [`crab-app`](../crab-app); see the
[product commands and V26 acceptance](../README.md). Sections below retain
capture-time native/provider evidence and its limits.

Swift-free Rust bindings and a main-thread, windowed CEF C API host for the
validated isolated CEF 150.0.9 framework. The host uses the normal CEF child
`NSView` embedded in a Rune supplied parent; it does not use OSR or Swift.
`crab-cef-probe` remains a metadata-only diagnostic and does not initialize
CEF. `crab-cef-helper` dispatches CEF subprocesses from a dedicated helper
executable.

```sh
cargo test -p crab-cef --features native-host --offline
cargo run --offline -p crab-cef --bin crab-cef-probe -- \
  --framework /path/to/Chromium\ Embedded\ Framework.framework --bootstrap-check
```

`--framework` accepts a `.framework` directory or its Mach-O binary. Loading a dynamic library can execute image initializers; only pass a trusted framework. The probe calls the pinned C signatures for `cef_api_hash(int,int)`, `cef_api_version(void)`, and `cef_version_info(int)`. `cef_api_hash(14800, 0)` must match the Mac platform hash before the version tuple is accepted. Function pointers never outlive their `Library` handle. No runtime-global handles or leaked symbols are retained.

The expected CEF/Chromium tuple and API hash are copied from the passed `spike/rune-cef/.cache/cef150-evaluation/framework-api-check.json` and matching `preparation.json` receipt. This is evidence for the cached CEF 150 evaluation framework only; it does not change production CefSwift/CEF 148.

## Historical V25 profile and authentication runtime

V25 live acceptance covers persistent Profile A/B plus an opt-in in-memory
Private profile. Private cookie, localStorage and auth cache shared within the
session and were discarded when its last tab closed. After restart a fresh
private identity opened `about:blank` with no
restored draft, while A/B markers persisted. Authentication uses a
nonblocking IO-thread queue and one-shot resolution fenced by request ID,
browser, profile and document. Nine exact native Basic-auth challenges were verified,
including retry, keyboard containment, delayed background arrival, navigation
and captured-tab-close cancellation. Credentials are held in secure transient
fields and never logged or persisted. Two clean exits reported zero owned CEF
processes and an unlocked writer. See the [V25 auth/private receipt](../../spike/rune-cef/rust-auth-private-validation.json)
for the 45-case fixture and 170 Rust tests (141 workspace, 29 consumer).

The package flag `--private-profiles` implies the persistent A/B preview and
adds the session-only profile. Only fixed-loopback Basic credentials are
qualified. Proxy/Digest, real providers, keychain behavior, broader privacy,
IME, VoiceOver, mixed agent/profile mode and full product cutover remain open.

### Historical V23 profile runtime

V23 verified persistent A/B isolation across restart, profile-scoped downloads,
background permission badges that preserve draft focus, cross-profile
Review→Stay, and last-tab close with the peer profile surviving. Its 43-case
fixture and 159 tests are in the [V23 receipt](../../spike/rune-cef/rust-profile-validation.json).
The convenience constructors use a persistent default profile and can return
`ProfileContextNotReady` during asynchronous context initialization. The V23
receipt's cache-path and migration notes describe that version's evidence.

## Historical V17 own-tab journey preview

The pagination mutation token tracks child and text changes; attribute/CSS-only
changes do not advance it.

The opt-in Rune candidate uses `spike/rune-cef/package-rust-browser.py
--agent-journey` with the Rust-owned `crab-agent` provider. Eleven tools execute
while all 69 descriptors remain discoverable: `capabilities`, six browser
state reads, and `open_tab`, `navigate`, `wait_for_navigation`, and
`get_page_text`. It runs in a disposable nonprivate agent profile with
connection-owned tabs. New tabs stay in the background; navigation refuses the
foreground tab. Page text comes from one fixed top-document script and returns
plain text only (8 KiB default, 32 KiB maximum), with a mutation-generation
token for pagination and document/ownership checks. The token observes
child/text changes, not attribute- or CSS-only changes. Child frames and
`content_quiet` are unavailable; arbitrary JavaScript is not accepted.

The V17 actual-CEF MCP verifier completed once with 45 requests, one
abandoned/canceled read, and 42 audit events. A separate same-build GUI launch
verified native Find: three matches, Next 1→2, Shift-Return 2→1, no-match, and
Escape restoring the draft and native keyboard input. The V16 background-open
focus regression is fixed: CEF `on_set_focus` vetoes hidden/new browser focus,
and Find focus survives opening background tabs A and B. The MCP verifier quit
with zero owned processes and removed the socket, discovery file, and private
parent directory; the separate screenshot launch was left open. No page
markers appeared in runtime, CEF, or audit logs.

The Rust suites pass 126 tests (113 workspace, 13 consumer; 38 CEF tests, with
the nested child probe counted once). See the final
[V17 journey receipt](../../spike/rune-cef/rust-agent-journey-validation.json).
V14-V16 Find focus failures are retained as historical iterations. This is
bounded preview evidence, not full migration or a ledger promotion.

## Historical V20 native permission and download services

The V20 actual-CEF run completed 45 MCP requests plus one abandoned read and
recorded 42 audit events. Quiet permission arrival and Escape preserved the
message draft. Direct-click geolocation Deny passed in a separate same-binary
session;
fake camera Allow produced one video track, and Stop reduced it to zero. The
run used fake devices and made no real hardware capture or OS permission grant.
Four required downloads completed with matching bytes. Explicit cancel, tab
cancel, and window quit each ended as CEF-canceled with successful cleanup of
private partial directories; interrupted reason 38 also cleaned its partial
directory. A slow completion preserved its bytes after close review opened. Final quit reported zero owned CEF instances. Eleven tools execute and all
69 catalog descriptors remain available.

The final suite has 142 tests (129 workspace, including 54 CEF; 13 consumer).
See the [V20 native services receipt](../../spike/rune-cef/rust-native-services-validation.json).
V18 remains diagnostic history; V19 was not launched after a format-only
failure. Return activation and Tab containment failed at V20; the later
[V21 keyboard receipt](../../spike/rune-cef/rust-keyboard-validation.json)
records the bounded keyboard pass. IME, VoiceOver, narrow-layout, real hardware/OS grants,
profile/authentication, Open/Reveal, persisted history, and complete Swift-free
product cutover remain unverified. The V17 preview was open at the V20 capture;
that historical state does not describe V23. `MASTER-PLAN.md` is the sole active
execution queue.

### Historical V12/V13 read-only endpoint

V12 and V13 ran the separate `--agent-read` endpoint. Its live-read evidence is
in [`rust-agent-read-validation.json`](../../spike/rune-cef/rust-agent-read-validation.json).
That endpoint remained read-only. `MASTER-PLAN.md` is the sole active execution
queue.

On macOS, `--bootstrap-check` installs `CrabCefRustApplication` through `objc2`
on the main thread, verifies CEF's application protocol hierarchy, and checks
the event-handling flag. It rejects an incompatible existing application class.
The optional Rust host initializes CEF with external message pumping and
windowed rendering, retains the Rune parent `NSView`, creates native browser
children, and exposes navigation, resize, visibility, focus, state, close, and
explicit shutdown operations. Browser creation is gated on
`on_context_initialized`; shutdown waits for all `on_before_close` callbacks.
CEF helper processes initialize the macOS sandbox before loading CEF. The V11
internal Rune preview passed bounded live checks for native Review of alert,
confirm and prompt dialogs; request-ID matching; Stay/Leave and serial quit;
titlebar-close interception; merged Rune/Chromium accessibility; concealed tab
hit testing; the atomic v7 store; and its own disposable single-profile
topology. Its native flow receipt is
[`rust-native-flows-validation.json`](../../spike/rune-cef/rust-native-flows-validation.json).
These checks validate an isolated preview, not product use, real-profile
keychain acceptance, full migration or the remaining browser gate. Send and
Snip remain unavailable in that preview.

The generated bindings are checked in, so builds do not need bindgen. To
reproduce them on macOS, install/use bindgen 0.72.1 and run
`rust/crab-cef/generate-bindings.sh` with the pinned CEF 150.0.9 headers.
Generation pins `CEF_API_VERSION=14800` (matching the loader's stable API hash),
and the wrapper fails at preprocessing if the pin is absent or different. A
Rust compile-time assertion also checks the generated version constant against
the loader. Generation used Apple clang 21, the Command Line Tools macOS 27.2
SDK, and deployment target `arm64-apple-macosx15.0`. SHA-256 receipts for the
direct input headers:

| Header | SHA-256 |
| --- | --- |
| `cef_app_capi.h` | `d2b151ddb4fccf029ae738e6861fdab9283cb17d55c8882397f0207fb40b33fe` |
| `cef_browser_capi.h` | `0ebe46b612fa6459800febce4167b90321ef618ccdfa20a7a74bad859cf0719e` |
| `cef_client_capi.h` | `d604f8788909286d373af1902c8e29b2c0e21562000eb29efda3c7aea764446b` |
| `cef_display_handler_capi.h` | `7124e978f1f5ec9d29556cd85bf45d9c99c7bf84f26f43deb4b1b987ca03c698` |
| `cef_life_span_handler_capi.h` | `116d46c14da9cf34dc0a2ec66ad218b9d3f7757e233c132f14e37eb73e37ed2b` |
| `cef_load_handler_capi.h` | `47a2c3f310971b2149812b83bea921956f4fe204ebacbdc9ca2e151568c6ad0e` |
| `cef_frame_capi.h` | `a5581cf567b53cfd4a4641fb6033a90a582a25e51b5444dc93703dfb2847f812` |
| `cef_string_types.h` | `2facfc70baf86241ef36428d074776336ba718cebefebd7e1aa94423ba6997b5` |
