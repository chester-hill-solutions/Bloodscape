# Rune + CEF feasibility spike — disposable

> **Active replacement, 2026-11-15:** `crab-rust-browser` uses the Swift-free `rust-cef` backend and `rust/crab-state`; its current opt-in V25 package is `package-rust-browser.py --private-profiles` (persistent A/B plus a session-only Private profile). Live checks verified private cookie/localStorage/auth-cache sharing followed by fresh private identity and blank restore, persistent A/B markers, and nine fixed-loopback Basic-auth request flows including retry, cancellation, keyboard containment and focus preservation. Two separate clean exits reported zero owned CEF processes and an unlocked workspace writer. The [V25 receipt](rust-auth-private-validation.json) records 141 workspace plus 29 consumer tests and 45 fixture cases; the V24 diagnostic status/harness correction is included in this run. Historical V23/V11/V17/V20 receipts describe capture-time state; the earlier [first Swift-free browsing slice](rust-native-browser-validation.json) and transitional Swift-host Harbour receipts ([first page](harbour-first-page-validation.json), [Find](harbour-find-validation.json)) remain historical. Proxy/Digest and real-provider auth, keychain, broader privacy, IME, VoiceOver, mixed agent/profile mode, full product cutover and the remaining browser gate remain open. Send and Snip are unavailable. [MASTER-PLAN.md](../../MASTER-PLAN.md) is the sole active execution plan.

This directory retains the historical Rune/CEF feasibility work. The current
application candidate is the opt-in Swift-free Rust browser; this spike remains
isolated from the product package, real profiles, production transports and
shipping bundles.

## Swift-free internal candidate

### V25 private-profile and authentication acceptance

The current opt-in package uses `package-rust-browser.py --private-profiles`,
which includes persistent Profile A/B and adds an in-memory Private profile.
Live checks verified Private cookie, localStorage and auth-cache sharing within
a session, followed by a fresh private identity, blank tab and draft after
restart; A/B markers persisted. Nine exact native auth requests passed: A
success and new-tab sharing; B's default Cancel via Return; rejection/retry
with fresh-cleared fields; Tab containment and Return submit; Escape cancel;
delayed B arrival before and after A draft focus; and navigation/captured-tab
close cancellation. Two clean exits reported zero owned processes and an
unlocked workspace writer. See the [V25 auth/private receipt](rust-auth-private-validation.json)
for 141 workspace plus 29 consumer tests and 45 fixture cases.

The auth callback queues nonblocking from CEF's IO thread and resolves one-shot
requests only for the captured browser, profile and document. Credentials stay
in secure transient inputs and are not logged or persisted. Acceptance covers
fixed loopback Basic credentials only; proxy/Digest and real providers remain
open. V25 is the current package and review copy; earlier receipts keep their
capture-time state.

The opt-in does not qualify mixed agent/profile mode, real profiles or keychain,
full privacy guarantees, IME, VoiceOver, full Swift-free product cutover or the
remaining browser gate. Send and Snip are unavailable. `MASTER-PLAN.md` is the
sole active execution queue.

#### Historical V23 two-profile acceptance

V23 verified persistent A/B isolation after restart, background permission
badges without stealing draft focus, profile-scoped downloads, cross-profile
Review→Stay and last-tab close with the peer profile surviving. Its 43-case
fixture and 159 tests (135 workspace, 24 consumer) are in the
[V23 profile receipt](rust-profile-validation.json). V25 adds the private
session and auth coverage above.

The V11 native flow receipt remains historical evidence. It covers the
disposable v7 store and bounded dialog, accessibility, and close flows; it does
not establish product migration or full IME/VoiceOver acceptance.

### Historical V17 own-tab journey acceptance

The pagination mutation token tracks child and text changes; attribute/CSS-only
changes do not advance it.

The current opt-in candidate is packaged with
`package-rust-browser.py --agent-journey`. Eleven tools execute while all 69
catalog descriptors remain discoverable: `capabilities`, six browser-state
reads, and `open_tab`, `navigate`, `wait_for_navigation`, and `get_page_text`.
The preview uses a disposable nonprivate agent profile and connection-owned
tabs. New tabs open in the background; navigation refuses the foreground tab.
Page text is plain text from one fixed top-document script (8 KiB default,
32 KiB maximum). Pagination uses a mutation-generation token; document identity
and session ownership are rechecked. Child frames, arbitrary JavaScript, and
`content_quiet` waits are unavailable. Disconnect cancels pending work and
unclaims tabs without closing them.

The V17 actual-CEF verifier passed, completing 45 MCP requests
plus one abandoned/canceled read and recorded 42 audit events. Native Find
verified three matches, Next 1→2, Shift-Return 2→1, a no-match result, and
Escape restoring the draft and native keyboard input. V16's concurrent
background-open focus failure is fixed: CEF `on_set_focus` vetoes hidden/new
browser focus, and Find stays focused through background opens A and B. Cmd-Q
left zero owned processes and removed the socket, discovery record, and private
parent directory. No page markers appeared in runtime, CEF, or audit logs.

The Rust suites pass 126 tests (113 workspace, 13 consumer; 38 CEF tests, with
the nested child probe counted once). The final
[V17 journey receipt](rust-agent-journey-validation.json) records acceptance.
V14-V16 remain historical journey runs, including the Find focus failures
fixed here. The preview is bounded evidence, not full migration or ledger
promotion. `MASTER-PLAN.md` is the sole active execution queue.

### Historical V20 native permission and download services

The V20 actual-CEF run completed 45 MCP requests plus one abandoned read and
recorded 42 audit events. Quiet permission arrival and Escape preserved the
message draft. Direct-click geolocation Deny passed in a separate same-binary
session;
fake camera Allow produced one video track, and Stop reduced it to zero. The run
used fake devices and made no real hardware capture or OS permission grant.
Four required downloads completed with matching bytes. Explicit cancel, tab
cancel, and window quit each ended as CEF-canceled with successful cleanup of
private partial directories; interrupted reason 38 cleaned its partial
directory too. A slow completion preserved its bytes after close review opened. Final quit reported zero owned CEF instances. Eleven tools execute while
all 69 catalog entries remain available.

The final suite has 142 tests (129 workspace, including 54 CEF; 13 consumer).
See the [V20 native services receipt](rust-native-services-validation.json).
V18 remains diagnostic history; V19 was not launched after a format-only
failure. Return activation and Tab containment failed at V20; the later
[V21 keyboard receipt](rust-keyboard-validation.json) records the bounded
keyboard pass. IME, VoiceOver, narrow-layout, real hardware/OS grants,
profile/authentication, Open/Reveal, persisted history, and full Swift-free
product cutover remain unverified. The V17 preview was open at V20 capture and was subsequently closed during cleanup. `MASTER-PLAN.md` remains the sole active
execution queue.

#### Historical V12/V13 read-only endpoint

V12/V13 used the distinct opt-in `--agent-read` surface; its live evidence is
in [the read-only endpoint receipt](rust-agent-read-validation.json). Those
runs remain read-only history and are not evidence for the V17 journey tools.

To rebuild from the repository root with the existing cached toolchain/CEF:

```sh
export CARGO_HOME="$PWD/spike/rune-cef/.cache/cargo"
export RUSTUP_HOME="$PWD/spike/rune-cef/.cache/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
export RUSTUP_TOOLCHAIN=1.99.1
export CARGO_TARGET_DIR="$PWD/spike/rune-cef/.cache/harbour-evaluation/workspace/spike/rune-cef/target"
export CARGO_BUILD_JOBS=2 CARGO_INCREMENTAL=0 CARGO_PROFILE_DEV_DEBUG=0
cargo build --manifest-path spike/rune-cef/Cargo.toml --features rust-cef --bin crab-rust-browser --locked --offline
cargo build --manifest-path rust/Cargo.toml -p crab-cef --features native-host --bin crab-cef-helper --locked --offline
python3 spike/rune-cef/package-rust-browser.py \
  --browser "$CARGO_TARGET_DIR/debug/crab-rust-browser" \
  --helper "$CARGO_TARGET_DIR/debug/crab-cef-helper" \
  --framework 'spike/rune-cef/.cache/cef150-evaluation/extracted/cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_macosarm64_minimal/Release/Chromium Embedded Framework.framework' \
  --output spike/rune-cef/.cache/CrabRustBrowser-local.app
```

The packager refuses to overwrite an existing output. Each output stem gets its
own bundle identifier and disposable support directory, so candidates can be
distinguished by output name. `--fixture PATH` selects the local HTML fixture
(the default is `rust-browser-fixture.html`). For audited builds,
`--compile-receipt PATH` checks source and binary hashes against a compile
receipt. The default framework path is cloned and ad-hoc signed for internal
evaluation. To preserve the signature of an already signed embedded CEF clone,
pass `--reuse-framework-signature --framework-source-receipt PATH`; the
packager verifies the source receipt points to that framework and checks its
signature before reusing it. This recipe is not a distribution or real-profile
cutover.

## Results, 2026-11-11

| Check | Result | What it establishes |
|---|---|---|
| Pinned Rune source | Retrieved `cfd4340f700f4534bfd56af4923cde925a512682` | Matches the researched revision; upstream has since advanced. |
| Window library | Inspected actual winit 0.30.13 crate; SHA-256 matches Rune's lockfile | It reuses `NSApplication.sharedApplication`, installs its delegate, and swizzles `sendEvent:` while preserving the previous implementation. It no longer insists on a winit-specific application subclass. |
| Native bootstrap mechanics | **PASS**, compiled and executed against the actual vendored `CEFApplication.m` | Shared singleton/class and CEF protocol survive; a normal forwarding swizzle invokes CEF once, with its handling flag true inside dispatch and restored afterward. |
| Rust/Rune consumer build | **PASS** | Rust 1.99.1 installed privately; pinned source, required `wgpu-hal` patch and checked-in Cargo lockfile compile. No upstream source patches required. |
| Rune window with CEF application class | **PASS** | Real winit/Rune window created with the existing CEF application instance. Rune button accepts pointer and Space activation, updates count and appears in native AX. |
| Real CEF pages in Rune window | **PASS, bounded** | An isolated CEF/Chromium 150 candidate renders one or two local fixtures in native windowed child views. Two stable browser IDs survive resize, logical conceal/show, independent close and navigation callbacks. Single-pane mode remains available for bridge regression. Shared production Vendor/CefSwift remains pinned to CEF 148. |
| Retained tabs | **PASS, bounded, opt-in** | Three sequential tabs retained six stable browser IDs and four pane drafts. Background page alerts stayed passive while the peer remained focused and editable; switching back restored the paused page's AX subtree before Review. Basic authentication, scoped Stay/Leave, last-tab shutdown and queued Cmd-Q cancellation passed. The UI enables tabs only with `CRAB_RUNE_TABS=1`; default mode remains the legacy two-pane shell. |
| Page input and Japanese IME | **PASS, bounded live observation** | Trusted page input, Japanese composition, Kanji conversion, candidate cycling and Escape were observed. Committed native field value was `日本`. A peer editor retained marked composition while a quiet page alert arrived and while its requesting pane was concealed. |
| Rune address-field IME | **PASS, bounded live observation** | Japanese Hiragana `にほん` committed without submitting navigation; Escape outside composition restored the current URL. The full candidate-panel geometry was not verified. |
| Native select and page scrolling | **PASS**, observed in live UI | Menu opens above the page; choosing Second option changes selection. Scroll reaches the fixture's bottom target. |
| Return to Rune controls | **PASS, bounded** | In the enabled single-pane regression, physical Rune click plus Space produce count 2. Deliberate dialog Review returns to the original editor in live CUA. |
| Graceful finish and native quit | **PASS, bounded** | Finish and Cmd-Q shut CEF down before exit; native quit audit reports zero initialized runtime and zero owned browsers. No helpers remain. |
| Close cancellation and quit | **PASS, bounded live sequence** | AppKit close through the diagnostic control, Command-W, and Rune’s Close menu each waited for deliberate Review; Stay preserved both drafts and peer focus. Quit closed the accepted left page, allowed Stay on the right, then succeeded on retry after right Leave. Six distinct callbacks were reviewed once each; CEF shut down before exit with zero owned browsers and no helper processes. Physical titlebar pointer action and production archival remain unverified. |
| Combined native accessibility | **PASS, bounded prototype** | Ordered host registry preserves Rune AX nodes and exposes each Chromium subtree once. Two-pane discovery/actions, values/focus, scoped hit tests, parent chains, visibility and detach pass. Single-pane bridge-off omission reproduces; bridge-on passes. Full VoiceOver remains unvalidated. |
| JavaScript alert/confirm/prompt | **PASS, bounded prototype** | Five deliberate answer paths pass. Arrival preserves peer focus/selection and typing; Reload explicitly cancels old-page callbacks before reloading. No auto-answer on arrival. Japanese peer composition during a quiet alert was also observed; OS notification behavior remains untested. |
| Resize and paused-alert hide/show | **PASS, bounded live observation** | Native titlebar resize preserves browser identities and field values. Logical concealment uses alpha zero, AX hidden state and hit-test exclusion while leaving the CEF native view unhidden. During a paused alert, the same pending request and the requesting page's AX subtree remain available after show, before Review; peer selection, typing and marked composition remain intact. Earlier `NSView.isHidden` experiments lost the paused page's AX cache and are historical, superseded diagnostics. |
| Browser address/navigation | **PASS, bounded live sequence** | Strict provenance-bound navigation and paused-alert accessibility verifiers pass. Immediate typed URLs on both panes, draft retention through polling and Escape restore, page-click address sync, history, redirect, slow-load Stop, Reload, 503 and refused-connection attempted URL all passed. This does not pass the 75-case gate. |
| File selection and cross-origin input | **PASS, bounded CEF 150 regression** | Single and multiple selections retain their DOM FileLists after a trusted chooser Cancel, with no extra input/change events. Two generated uploads reached the local fixture with matching filenames, sizes and hashes. Cross-origin keyboard editing and Unicode paste pass. Broader FILE-03 coverage remains open. The old CEF 148 cancellation failure remains as historical evidence. |
| Download cancellation and interruption | **PASS, bounded lifecycle** | A live slow download was canceled after partial progress; a second was interrupted by the fixture's content-length mismatch. Both partial directories were removed. CEF reports zero terminal bytes for both outcomes, so partial progress is proven from the cancel intent/accepted receipt and the exact interrupted payload byte count is not claimed. Five repeated policy callbacks reused the same download identity and destination. Close/quit during an active transfer remains unverified. See [BV-63](bv63-download-lifecycle-validation.json). |
| PDF viewing and HTTPS | **PASS, bounded separate runs** | The loopback PDF displayed three pages and passed page, zoom, scroll, Return/Back, Download and Print/Cancel observations; its saved file matched the fixture. A separate final candidate loaded one W3C HTTPS PDF and downloaded 13,264 bytes matching a verified reference hash. Reopening downloads, Save As, print output and broader WEB-04 remain untested. See [BV-66](bv66-pdf-validation.json). |
| Page find controls | **PASS, bounded; AX action reliability partial** | Single Return, Next/Previous, Shift-Return, spaces, Escape text retention, Cmd-F repeat, Cmd-L, pane/tab switches and reload target retention passed on the final candidate. Four native focus receipts succeeded. Batched AX Next/Close after a pane switch produced no native request; pointer retry worked. This unisolated AX-action failure and the prototype bridge's lack of exposed CEF find-result callbacks keep MAC-01 partial. See [BV-64](bv64-find-validation.json). |
| Quiet HTTP authentication | **PASS, bounded live sequence** | Arrival preserves peer focus, selection and continued typing; deliberate Review alone opens labeled username/secure-password fields. Cancel returns to the peer. Wrong credentials produce a quiet retry; valid fixture credentials succeed. Navigation, Stop and page close cancel waiting callbacks. Six callback identities resolve once, followed by clean shutdown. |
| VoiceOver | **NOT VERIFIED** | VoiceOver was temporarily enabled, but desktop tooling could not expose its navigation/search panel or spoken output, so no navigation pass is claimed. VoiceOver was restored off. Canadian input source, input-menu setting, Globe-key action and English (Canada) dictation setting were also restored. |
| Remaining browser matrix | **NOT VALIDATED** | Other IME scenarios, actual VoiceOver, OS notifications/background activation, overlays beyond the paused-alert observation, full tab/window workflows and the 75-case gate remain open. |

**Verdict:** the ordinary Rune host has passed bounded live checks for one/two
native pages, opt-in retained tabs, mixed AX bridging, trusted input, Japanese IME,
quiet alerts, logical hide/show, resize, and the current provenance-bound navigation sequence.
The provenance-bound beforeunload sequence also passes AppKit diagnostic close,
Command-W, Rune Close-menu and Command-Q with explicit Stay/Leave decisions.
Closing is sequential: an earlier page accepted with Leave stays closed when a
later page chooses Stay. Quiet Basic authentication and cross-origin editing
now have bounded live passes. An isolated CEF 150 evaluation fixes the confirmed
chooser-cancel defect and passes bounded file-picker, navigation, paused-alert
accessibility, authentication and close checks. The shared production CEF pin
remains at 148; this experiment changed neither that dependency nor the primary
Vendor/CefSwift copy. FILE-03, AUTH-01, AX-02 and the full 75-case gate remain
open; this is not a production UI replacement or migration approval.

Multiple native windows now have **bounded live acceptance** behind
`CRAB_RUNE_WINDOWS=1` (default `0`), separate from `CRAB_RUNE_TABS=1`.
The final CEF 150 candidate passes independent window/tab/navigation/draft checks,
quiet background-alert focus/selection/typing, both real AX trees, native local
Close, serialized global Quit and focused legacy regressions. Live testing found
and repaired stale tab closing flags after window-close Stay; five native Stay
snapshots and subsequent tab actions verify the fix. All 23 native tests pass.
See [BV-38 consolidated evidence](bv38-window-validation.json), including the
historical failure and final-source fingerprints. The tested multi-window/tab
configuration is restored; the app, helpers and fixture server are stopped.
Broader window workflows and the full 75-case migration gate remain open.

Generic geolocation prompts now have **bounded quiet Block/Dismiss acceptance**
in the isolated CEF 150 prototype. A request remains pending while the page and
foreground editor stay usable; deliberate Review completes the original request.
Background windows/tabs retain selection and typing. Navigation, Reload, Stop,
tab close, native dismissal and quit with an open sheet clean up the matching
callback. JS alerts/authentication, local/global Stay and both legacy modes were
rechecked. All 27 native tests pass. See [BV-40 permission evidence](bv40-permissions-validation.json).
That BV-40 scope excludes Allow and device permissions. The newer media slice
below extends the prototype; the 75-case migration gate stays open.

Top-level camera and microphone requests now have **bounded synthetic-device
acceptance**: quiet Review with Block, Dismiss/Escape and Allow Once; exact camera,
microphone and combined streams; page Stop; native capture-state indicators in
chrome/tabs/windows; and explicit browser document reload to stop sharing.
Navigation, Reload, Stop, tab close, document replacement and quit clean up pending
callbacks. Background selection/typing, same-document retry, separate incognito
browser contexts, alert/auth/location and Stay/legacy regressions were checked.
All 32 native tests pass. See [BV-54 media evidence](bv54-media-validation.json).
The initial microphone stream took about 32 seconds; warm combined startup was
subsecond. Performance remains unvalidated.

At BV-54, physical-device approval was pending. Tool review rejected a real-camera grant,
yet a live track was subsequently observed and immediately stopped; its cause is
unverified and it is excluded from pass claims. The fixture records no media and
uploads none. With subsequent explicit user approval, [BV-55](bv55-platform-media-validation.json)
passed non-synthetic camera Allow, Stop, fresh Review and Block, with clean quit.
Camera authorization was already present; device identity was not collected.
Microphone and combined requests stalled before any Host permission receipt;
two audio-helper samples show a synchronous CoreAudio/HAL wait. Their platform
checks remain open. OS denial, full embedded-frame capture,
remembered-grant revocation and persistent-profile isolation remain open. Desktop
capture keeps the existing denial fallback. The final stopped
package uses windows/tabs enabled and synthetic devices enabled.

Embedded device requests use the same quiet Review queue. The earlier [BV-56
attempt](bv56-frame-media-validation.json) had bounded lifecycle evidence but
failed full frame acceptance because cross-origin combined capture did not
return its page result. That incomplete attempt is superseded by the later strict
BV-62 run below; retain the original failure as diagnostic history. The full
75-case gate remains open.

[BV-62 frame validation](bv62-frame-media-validation.json) passes the strict
two-window iframe sequence: Frame A camera Allow/Stop, cross-origin Frame B
combined Allow/Stop, fragment retention, exact-frame cancellation with its sheet
open, surviving sibling request, same/cross-origin replacement with fresh
Review, and the top-level regression. All ten native permission requests were
correlated; five altered-log controls were rejected. The run's source snapshot is
the pre-integration `0ace9bd…` candidate, so this evidence is not attributed to
the later BV-63 download build. The 75-case gate remains open.

The [audio host comparison](bv57-audio-host-comparison.json) reproduces the
microphone/combined startup stall with both Rune and an AppKit-only shell sharing
the same CEF 150 native library, helper, framework and fixture. Camera completes
in both; audio requests exceed a measured 60-second post-Allow bound and are
aborted by reload. A standalone CoreAudio configuration program also waits while
assigning the default USB input to an AudioUnit, without CEF or Rune and without
starting capture. Deferring initialization does not resolve that wait. This
isolates an attachment failure on the current audio route; it does not establish
an audio fix or complete the browser gate.

[BV-59 recovery attempts](bv59-audio-recovery.json) timed out at that same
native attachment call. The Sound pane did not apply an alternate input, and
Activity Monitor quit attempts did not restart CoreAudio. A terminal restart
requires local administrator authentication. The original candidate is unchanged;
microphone and combined capture still needed verification at that point.

[BV-61 media recovery](bv61-media-recovery.json) now passes the native attachment
probe after the user reported microphone access. Separate top-level synthetic
and non-synthetic runs each complete camera, microphone and combined capture,
then trusted Stop ends every requested track and native capture becomes inactive.
Both quit cleanly. No audio-service restart or route change was performed; the
exact permission change/root cause is not established. A checker ordering error
was corrected with seven regressions, while historical audio stalls remain
classified as failures. Original package settings/provenance were restored.
Full iframe capture and OS/device permission coverage still need acceptance.

[BV-60 download validation](bv60-downloads-validation.json) passes six real-link
cases: ASCII, same-name repeat, redirect, Unicode name, unknown content length
and a deterministic 2 MiB response. The allocator's reproduced Unicode filename
loss is fixed; separate destination directories prevent repeated names from
overwriting each other. The verifier checks trusted clicks, exact callback
ownership, contained paths, actual bytes/hashes and clean shutdown. Native,
fixture, verifier and provenance checks pass (34 + 18 + 10 + 5). The page and
peer draft remained intact. Download cancellation/recovery, reveal/open,
destination selection and large-file stress coverage remain open.

[BV-63 download lifecycle validation](bv63-download-lifecycle-validation.json)
adds a live partial cancellation and a fixture-induced content-length mismatch.
The cancel intent and accepted receipt agree on partial progress; the terminal
CEF byte counter resets to zero for both outcomes. The interruption reason is
`SERVER_CONTENT_LENGTH_MISMATCH` (38), but no exact interrupted payload count is
claimed. Both partial directories were removed, and five retry policy callbacks
reuse one download identity/destination between a single start and finish. The
superseded initial diagnostic (seven starts, two finishes) remains preserved.
The run records 41 native, 21 fixture, 13 lifecycle-checker and five provenance
checks (80 total); it is a bounded pass, not a full FILE-02 or 75-case pass.
Definitive browser close/quit while a download remains active is still unconfirmed.
The exact BV-63 source/runtime snapshot is archived in
`.cache/bv63-source-snapshot`; the later Find-control candidate is separate and
is not represented by this download result.

[BV-66 PDF validation](bv66-pdf-validation.json) records two separate bounded
runs. The loopback journey used source fingerprint `0795a772…` and the archived
snapshot at `.cache/bv64-fixed-source-snapshot`. The built-in viewer
showed a three-page document with accessible page text. Page 3 displayed the
Finish text, native scrolling changed the page to 2, and returning to page 1
showed the first page. The PDF Return link navigated to the fixture and browser
Back restored the viewer. Native Download saved 1,576 bytes matching the exact
fixture SHA-256. Print opened the native dialog; after a stale first Cancel
attempt was refreshed, Cancel returned to the PDF while preserving the peer
draft. The native log separately records one trusted click, one completed
download, matching identity and bytes, and clean zero-browser quit. A separate
HTTPS candidate (`591d8c…`) loaded the W3C dummy PDF in the built-in viewer and
downloaded 13,264 bytes matching a default-TLS-verified reference hash. Its
native log records the navigation, completed download, matching identity/bytes
and clean zero-browser quit. The two source manifests remain distinct. Reopening
downloads, Save As, print output, additional HTTPS PDFs and external-app fallback
remain untested; WEB-04, FILE-05 and the 75-case gate stay open.

[BV-64 Find validation](bv64-find-validation.json) records the final bounded
repair on source `591d8c…`: query spacing and Escape focus retention now pass,
and all four native focus receipts identify the selected browser. The earlier
deferred attempt could not focus the outer CEF view; the final implementation
targets the actual receipt responder. Batched AX Next/Close after pane switching
still produced no native request while pointer retry worked, an unisolated AX
action failure. CEF has a find-result handler, but the current prototype bridge
does not expose it; result counts and no-match feedback remain unvalidated, so
MAC-01 and the full 75-case gate remain partial/open.

`appkit-host-control.py` builds, installs, reports and restores the diagnostic
shell. Installation requires the disposable app/helpers to be stopped and refuses
to overwrite a retained backup. The original executable, Info.plist, signature
metadata and provenance are restored exactly after comparison. The external
`observe-media-startup.py` and `verify-media-startup.py` bind event timing to raw
log bytes and distinguish a completed stream from an explicitly timed-out stage.
Native property/attachment probes and the metadata-only property tracer live in
`native/`; they are diagnostic artifacts, not an audio workaround.

To recover build space, thirteen inactive historical binary snapshots were
losslessly compressed as sibling `.gz` files after checking their decompressed
SHA-256 values. Sources, manifests and logs remain in place. The recovery map is
`.cache/bv64-lossless-binary-archives.json`: run `gzip -dk` on the desired archive,
verify the restored SHA-256 against that record, then `chmod 755` the executable
before using a historical restore command. The current packaged app is unaffected.

Further work is governed by the [75-case basic-browser validation gate](../../.plan/basic-browser-validation.md).
Complete that gate before further migration or redesign; the narrow passes here
do not establish everyday browser functionality.

Machine-readable evidence: [baseline-results.json](baseline-results.json),
[single-pane bridge-off](bv06-single-pane-control.json),
[single-pane bridge-on](bv06-single-pane-enabled.json),
[two-pane dialogs/reset](bv05-two-pane-dialogs.json), and
[two-pane native quit](bv06-native-quit.json), plus the newer
[IME/paused-alert observation](bv09-input-accessibility.json) and the
[native close-hook protocol result](.cache/native-close-hook-probe/result.json).
The strict provenance-bound [BV-13 close result](bv13-close.json),
[BV-13 navigation result](bv13-navigation.json)
and [paused-alert accessibility result](bv13-paused-alert-accessibility.json),
with the [current live observations](bv13-live-observations.json) and captured
log in `.cache/bv13-navigation-accessibility.log`, record those earlier bounded
passes and limitations. The [current build checks](bv10-build-checks.json)
are historical and distinguish compilation/packaging from the live acceptance
that was blocked during that earlier locked-Mac run.
The IME evidence is intentionally partial: `full_input_05_passed` and
`full_ax_02_passed` are both false in that record.
The [navigation verifier](verify-navigation.py) now has a final
provenance-bound bounded result. The
[close-hook protocol runner](run-close-hook-probe.sh) tests the delegate hook
without a displayed window.
The standalone close-hook probe does not establish live titlebar or quit behavior;
the BV-13 live record provides the bounded Cmd-Q result. Earlier
partial and failure records remain as diagnostic history. New verifiers require
a session provenance marker; older logs without it are historical and cannot be
used as current-candidate verification. The live focus, selection, input and
concealment outcomes were observed through desktop UI automation, not inferred
from page logs.

Native probe output:

```json
{"scope":"native-bootstrap-mechanics","singleton_preserved":true,"forwarded_once":true,"cef_flag_inside_dispatch":true,"cef_flag_restored":true,"passed":true}
```

The separate native-only test is deliberately limited. It recreates the normal forwarding
mechanism, **not winit itself**. Its AppKit dispatch destination is instrumented
inside that short-lived process; no real keyboard/mouse input is posted. It
does not test winit's Command-key-up fast path, delegate ownership, a live event
loop, IME, accessibility, GPU rendering, a loaded CEF runtime or browser shutdown.
The later live test covers rendering, trusted input and Finish-test shutdown;
neither test proves the complete native integration matrix.

The first native compilation found mixed Apple SDK/toolchain paths. The runner
now explicitly selects Xcode's own SDK; the native probe then compiled and passed.

Disk space initially blocked Rust setup; that was resolved by the user. The first
consumer build also needed an explicit workspace exclusion for the nested Rune
checkout. These are addressed by the runner/manifest. Cached CEF archives were
verified and packaged into this spike's own app/helper bundle after the prior
product bundle was removed during cleanup; no product rebuild was necessary.

The earlier input failures are retained as diagnostics. The latest bounded live
input record includes Japanese composition in Chromium and the Rune address
field, plus peer composition while the other pane has a quiet pending alert.
Those observations do not establish every IME, keyboard-shortcut, or focus path.

## Accessibility bridge — diagnosis and verified fix

The disabled-bridge control confirms Chromium's native subtree already contains
the page button while Rune's window-level tree omits it. Enabling Chromium AX
alone does not combine the trees. Rune's AccessKit adapter owns the root's child,
focus and hit-test responses; native child composition needs an explicit bridge.

[`NativeAXBridge.m`](cef-host/Sources/NativeAXBridge/NativeAXBridge.m) installs a
per-view runtime subclass after Rune's adapter is ready. It:

* Preserves the original Rune child list and appends the visible native page host.
  Chromium continues to generate its own DOM accessibility nodes.
* Uses Chromium's real native responder for focused-element queries when the
  page owns keyboard focus, and Rune's original response otherwise.
* Routes page hit tests through the physical native view. Chromium converts screen
  coordinates at that entry point; calling its DOM AX nodes with screen points
  directly is incorrect. [Chromium 148 native entry](https://github.com/chromium/chromium/blob/148.0.7778.218/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm),
  [DOM AX hit testing](https://github.com/chromium/chromium/blob/148.0.7778.218/ui/accessibility/platform/browser_accessibility_cocoa.mm).
* Keeps `NSWindow.contentView` and winit's view ancestry intact, holds no Rune root
  reference, and weakly references the native host. Detach removes the native
  entry and restores the original class when no later runtime subclass intervened.
  If one did, it leaves an inert forwarder instead of stripping that subclass.

The bridge changes no Rune, AccessKit or CEF dependency source. It is a
prototype-local native integration layer, not a supported upstream API.

| Same-build native audit | Bridge disabled | Bridge enabled |
|---|---|---|
| Chromium subtree exists independently | yes | yes |
| Rune controls exposed | yes | yes |
| Page controls exposed in combined tree | no | yes |
| Page point hit testing | fails | passes |
| Rune point hit testing | passes | passes |
| Parent chains and original content view | Rune preserved | both correct; content view preserved |

Live regression checks used the OS accessibility client to find exactly one
Rune button, page button and page field; activate the page button; enter
`rune-cef-test` with trusted input; read its value and focused state; Tab to the
page button; choose Second option in the native select; and return focus to Rune
with pointer plus Space. The two-pane live checks also preserved the same
requesting browser's page subtree across logical conceal/show while a JavaScript
alert paused its renderer. Hiding a view with AppKit's `isHidden` instead
invalidated that paused AX cache; that older experiment is not the current
concealment strategy.

[`accessibility-control.json`](accessibility-control.json) records the expected
failure with the bridge off. [`results.json`](results.json) records all nine
passing native AX assertions with the bridge on. Source, compiled Rust main and
native-library hashes match between those historical runs; bundle signature
hashes differ because the on/off launch configuration changes the signed
Info.plist. Those logs are diagnostic history, not current-candidate
verification; the new provenance marker binds future results to their actual
app executable, compiled sources and native library.

The registry resolves the observed omission for **two native page slots in one
Rune window**, with a single-pane control regression. Logical concealment now
keeps the CEF view unhidden while the host is transparent, excluded from hit
testing, and hidden from the combined AX tree. Live Japanese composition and
the page AX subtree survived a paused alert across hide/show. Actual VoiceOver
navigation, multiple native windows, full-screen/KVO lifecycle, and the complete
modal matrix still require validation; this bounded observation does not pass
the full 75-case gate.

## Run

From the repository root:

```sh
# Tiny native mechanics check, no Rust/downloads required:
bash spike/rune-cef/run.sh bootstrap

# Read-only disk-space gate:
bash spike/rune-cef/run.sh preflight

# Build/package the complete Rune + CEF probe (initial setup needs 10 GiB free):
bash spike/rune-cef/run.sh build-cef

# Launch the already-built app with isolated fixture/profile configuration:
bash spike/rune-cef/run.sh cef

# After typing rune-cef-test, clicking the page button, and Finish test:
bash spike/rune-cef/run.sh verify

# Recheck the complete two-pane navigation sequence and cleanup:
python3 spike/rune-cef/verify-navigation.py

# The local beforeunload fixture is served by fixture_server.py at /beforeunload.
# It records only whether the arm button received trusted input.

# Exercise the native window-close delegate protocol without displaying a window:
bash spike/rune-cef/run-close-hook-probe.sh
```

For the negative control, close the app, then package and launch with the bridge
disabled:

```sh
CRAB_RUNE_AX_BRIDGE=0 bash spike/rune-cef/run.sh package-cef
bash spike/rune-cef/run.sh cef
# Wait for the native audit, use Finish test, then verify the expected omission:
python3 spike/rune-cef/verify.py --ax-control
# Close before repackaging; restore the default enabled bridge afterward:
bash spike/rune-cef/run.sh package-cef
```

Rust downloads/toolchains live in ignored `.cache/`; Rust compilation lives in
ignored `target/`. The Swift helper build and CEF distribution are isolated under
`cef-host/.build` and `cef-host/.cef`. Rust setup does not change shell profiles or
install a global toolchain. Subsequent builds require 2 GiB headroom. Close the
probe before rebuilding or relaunching; do not run concurrent writers to its support root.
The consumer manifest repeats Rune's `wgpu-hal` patch and the runner selects
Rust 1.99.1. `Cargo.lock` pins resolved dependencies. The package uses the vendored
CEF bundler's supplied-executable test path to assemble/sign the Rust main binary
and isolated Swift helper; this is a development app, not a release package.

The Rust main installs the real CEF application subclass **before** Rune starts.
The Swift adapter initializes CEF with mock keychain storage, CDP disabled and an
incognito context in a dedicated temporary/test support root. Rune's native handle
is used only inside its callback; the adapter creates/owns a new child host and
does not retain the borrowed root pointer. CEF's existing external message pump
is reused, including its existing 30 Hz fallback timer; idle efficiency has not
been established by this test.

The separate `build` and `rune` modes remain useful for a Rune-only bootstrap
without a loaded Chromium runtime. `build` creates the native app bundle; `rune`
runs the standalone binary. Rebuild the desired mode explicitly before launching.

Logs are in `.cache/cef-window.log` and `.cache/support/cef.log`. The package
step records `.cache/build-provenance.json` and the launch session logs a matching
`RUNE_CEF_PROVENANCE` record. `verify.py` and `verify-navigation.py` compare that
record with the manifest and current compiled source, app executable, and native
library. Legacy sessions without provenance intentionally fail closed. Input
diagnostics record only this disposable fixture's test input. Finish and Cmd-Q
have bounded passes in their recorded runs. The latest close session passed
AppKit diagnostic close, Command-W, Rune Close-menu and Command-Q. Each of six
beforeunload requests had one deliberate Review. Stay preserved the remaining
drafts; Leave closed only the accepted page before proceeding sequentially.
The final quit audit reports zero initialized runtime and zero owned browsers;
no prototype or helper process remained. No Rune `WINDOW_CLOSE` marker preceded
CEF shutdown. Physical titlebar pointer action is still unverified.
Dock quit, relaunch/recovery,
full-screen/KVO, and pending-dialog shutdown combinations remain unvalidated.

## Authentication and file-selection batch

[Authentication verification](bv16-authentication.json) passes the real native
queue/review sequence, including rejection/retry and cancellation on navigation,
Stop and close. [Live observations](bv16-live-observations.json) distinguish UI
observations from log checks. The [final paused-alert AX regression](bv17-paused-alert-accessibility.json)
also passes after sharing the focus-restoration helper.

Two separate faults were repaired. CEF's [pinned login-routing switch](https://github.com/chromiumembedded/cef/blob/7ee53f5/libcef/common/cef_switches.cc)
lets the client receive challenges instead of Chromium opening its own prompt.
The client's IO-thread C callback also inherited Swift main-actor isolation;
the actual installed callback test trapped with signal 5 before the correction
and passed afterward. The complete native suite passes 14 tests; fixture tests
pass 7 and provenance tests pass 5. [Failure/repair evidence](bv15-auth-failure-diagnosis.json)
preserves the earlier failed runs.

The [recorded binding patch](patches/cef-auth-io-thread.patch) is applied
idempotently by `build-cef`, because `Vendor` is ignored by the repository.
It makes the auth C entry nonisolated and transfers its handler pointer safely
to the existing main-thread delegate hop. The build fingerprints the patch and
build script as well as the actual vendored source. To back out that correction,
remove the prototype's login-routing switch and automatic patch step before
reversing the recorded patch; otherwise the next prototype build reapplies it.

[File cancellation evidence](bv17-file-cancel-failure.json) records the
historical CEF 148 failure: the DOM file list went from two generated files to
empty on Cancel, with a second input/change event and no cancel event. This differs from the
[HTML file-picker cancellation contract](https://html.spec.whatwg.org/multipage/input.html#file-upload-state-(type=file)).
Chromium has an [upstream correction for this behavior](https://chromium.googlesource.com/chromium/src/+/d5961ec93358bb5a7f4cae6aa77c56f9007524a7%5E%21/),
but its `FilePickerEventsFix` feature is absent from the
[pinned 148 runtime feature list](https://github.com/chromium/chromium/blob/148.0.7778.218/third_party/blink/renderer/platform/runtime_enabled_features.json5).
The isolated [CEF 150 candidate record](cef150-candidate.json) captures exact
source proof and archive provenance. `prepare-cef150-evaluation.py` verifies
the archive and stable CEF API 14800 compatibility, then creates or verifies a
disposable clone under
`.cache/cef150-evaluation/workspace`. To reproduce the isolated build from the
repository root, the [official macOS arm64 minimal archive](https://cef-builds.spotifycdn.com/cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_macosarm64_minimal.tar.bz2)
must already be downloaded to `spike/rune-cef/.cache/cef150-evaluation/downloads/cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_macosarm64_minimal.tar.bz2` and extracted into `spike/rune-cef/.cache/cef150-evaluation/extracted/cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_macosarm64_minimal/`. The Rust/Rune toolchain and its private dependency/build caches must also already be available; the preparation script does not download them.

```sh
python3 spike/rune-cef/prepare-cef150-evaluation.py
cd spike/rune-cef/.cache/cef150-evaluation/workspace
bash spike/rune-cef/run.sh build-cef
```

The clone passed strict provenance-bound file-picker, navigation, paused-alert
AX, authentication and close checks. The [combined BV-22 result](bv22-engine-update.json)
records 14 native tests passing and confirms the production CEF 148 pin was
unchanged. Component records: [BV-19 file picker](bv19-file-picker.json),
[BV-20 authentication](bv20-authentication.json), and
[BV-21 close](bv21-close.json). Native zoom changed both pane bounds with
stable browser IDs. Physical titlebar close pointer action remains unverified.
The evaluation server, candidate helpers and keep-awake process were stopped;
the user's own caffeine process was left alone. No product sources or production
dependency pins were changed.

The opt-in retained-tab acceptance is summarized in
[BV-28](bv28-tabs-validation.json). BV-23/BV-24 verified tab retention and
quit behavior on an earlier source snapshot; BV-26 verified the Command-Q
interception repair and queued Stay/Leave decisions; BV-27 rechecked legacy
two-pane mode on the final compiled source. These records have different source
fingerprints, so they are not presented as one-binary evidence. The final
tab-enabled workspace was restored to the BV-26 manifest. Native tests passed
17 checks and provenance tests passed 5 checks. The live sequence used three
tabs. Model tests cover the eight-live-tab limit; the UI at that limit and
broader tab-management features remain unvalidated. The [reproduced pending-pane
Quit failure](bv25-pending-quit-failure.json) is retained beside its verified
[Command-Q repair](bv26-queued-quit-fix.json).

To refresh the isolated clone after editing canonical prototype sources, stop
the candidate first, then run from the repository root and rebuild:

```sh
python3 spike/rune-cef/prepare-cef150-evaluation.py --refresh-sources
cd spike/rune-cef/.cache/cef150-evaluation/workspace
CRAB_RUNE_TABS=1 bash spike/rune-cef/run.sh build-cef
```

`CRAB_RUNE_TABS` defaults to `0`, which retains the legacy two-pane interface.
The refresh replaces only canonical prototype source paths; it leaves the
isolated CEF 150 wrapper and generated build, cache, target and profile data in
place. Rebuild the refreshed sources before launching the candidate.

Preparation also applies and reverse-verifies
`patches/cef-permission-async.patch` and then
`patches/cef-media-permission-async.patch` inside the disposable Vendor copy. The
prototype's permission callback API requires this prepared workspace; the primary
Vendor copy and production CEF 148 pin are unchanged. Patch verification uses
path-local checks so a workspace without its own Git repository cannot silently
skip the changes.

## Execution tracking

The historical spike records bounded experiments and their limitations. It does
not maintain a parallel work queue. `MASTER-PLAN.md` is the sole active plan;
V17 native Find Next/Cmd-F acceptance is recorded above; all future work follows MASTER-PLAN.md.

## Primary sources

* [Rune event-loop creation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/event_loop.rs)
* [winit 0.30.13 application method swizzle](https://github.com/rust-windowing/winit/blob/v0.30.13/src/platform_impl/macos/app.rs)
* [winit event-loop setup](https://github.com/rust-windowing/winit/blob/v0.30.13/src/platform_impl/macos/event_loop.rs)
* [Actual CEF application implementation](../../Vendor/CefSwift/Sources/CCefAppKit/CEFApplication.m)
* [Migration plan](../../.plan/rune-ui-migration.md)

winit crate checksum: `a6755fa58a9f8350bd1e472d4c3fcc25f824ec358933bba33306d0b63df5978d`.

### Validation artifact availability

The checked-in receipts index the recorded local runs by hash. Raw screenshots,
AX captures, runtime/test logs, compiled-source archives and packaged apps live
in the ignored `.cache/` directory and are not included in Git. Reproducing a
journey creates new local evidence; a receipt is not a downloadable capture
archive or release bundle.

The optional loopback HTTPS fixture generates its own untrusted certificate and
private key locally under `.cache/fixture-tls/`. No TLS private key is shipped
in Git, and the fixture does not install a trust anchor.
