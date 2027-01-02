# Linux WPE WebKit migration build

`crab-headless` can be built with WPE WebKit for a disposable Linux guest without an X or Wayland server. The repository’s `make` command selects WPE on Linux and writes to `dist/wpe/release/`. This is an engineering build. The existing container and a plain Cargo build without `wpe` still select Chromium. Neither binary switches engines at runtime.

**Status:** The Linux service exposes 25 of the 28 current tools in this build. Use the [qualification procedure](#stabilization-gate) on one exact candidate before merging. A release also requires the [remaining capabilities and deployment checks](#scope-and-limits).

An earlier diagnostic build reproduced the wheel-page timeout with `timed_out: true` and `is_loading: false`. From commit to first accepted frame, the 400 px control took about 0.56 seconds and the 4,000 px control took 4.60–4.63 seconds. Adding two idle views changed the tall-page result by about 30 ms. Hiding the scrollbar reduced it to 3.90–3.98 seconds. The measurements locate most of the delay between load completion and presentation. They do not identify a particular renderer operation or establish behavior with concurrent active views.

The adapter overlaps the DOM check with presentation. An early run lost a pixel record to concurrent logging, so the fixture now records the sample time in the watcher and prints it on the main thread. At `0408f68e`, one series passed ten guests per mode. A repeat with identical executable hashes stopped at guest seven. The headed interaction page finished loading, but the service saw no frame for that generation before the five-second deadline. The client reported the timeout after 5,012 ms. The trace contains no arrival time for the missing frame.

## Build and exercise it

Use a Linux SDK with a C11 compiler, Cargo, `pkg-config`, `xkbcommon` (`libxkbcommon-dev` on Debian), and both `wpe-webkit-2.0` and `wpe-platform-headless-2.0` at 2.54 or newer. The test guest used Debian sid's `libwpewebkit-2.0-dev` and runtime 2.54.6-1. The target guest needs the matching shared libraries, WebKit subprocesses, graphics and fonts, D-Bus, Bubblewrap and a named unprivileged account. Use the guest's process supervisor to reap descendants. Keep the guest disposable, with loopback up and no external network.

**Include `xkb-data` even in display-free guests.** Preserve the full keyboard data tree, including the target of `/usr/share/X11/xkb` if it is a symlink to a versioned directory such as `/usr/share/xkeyboard-config-2`. The rules and their referenced keycodes, types, compatibility definitions and symbols must be readable by the service account. No X server is needed. Keep the guest data and XKB configuration fixed while the service runs.

Before connecting either display, the service uses libxkbcommon to compile the same `evdev` / `pc105` / `us` keymap as [WPE 2.54.6](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WPEPlatform/wpe/WPEKeymapXKB.cpp#L196-L225) and create its keyboard state. A failed check exits with status 1 and `WPE XKB keymap unavailable` before publishing the endpoint. Check the package contents, symlink targets and XKB include-path overrides. The integration gate first runs a separate process with unusable rules and requires this diagnostic, then uses the guest's normal configuration for the journey and the discovery contract.

From the repository root, with locked dependencies already provisioned:

```sh
pkg-config --modversion wpe-webkit-2.0 wpe-platform-headless-2.0 xkbcommon
cd rust
cargo test --locked --offline -p crab-browser-core -p crab-headless
cargo test --locked --offline -p crab-browser-core -p crab-headless --features wpe
cargo build --locked --offline --release -p crab-headless -p crab-mcp --features wpe
```

When invoking Cargo directly, both engines use the same output name within a profile. Build WPE last or give each build its own `CARGO_TARGET_DIR`. The root `make` command supplies a dedicated target directory. A WPE build rejects `--chrome`, locale, timezone, user agent and proxy overrides, including their environment settings. It will refuse to launch as root, with a WebKit sandbox override, or if `/usr/bin/bwrap` cannot create the required namespaces. The startup check targets the Debian guest's merged `/usr` layout. A successful preflight only establishes that namespace creation works. Inspect the running web process separately for isolation, seccomp and no-new-privileges; inspect the network process separately too.

Run in the guest as the named account, with a private writable home and runtime directory, Python 3 and no display environment:

```sh
env WPE_PLATFORM=headless LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe \
    WEBKIT_SKIA_ENABLE_CPU_RENDERING=1 \
    G_DEBUG=fatal-criticals dbus-run-session -- \
    python3 crab-headless/test-wpe.py --binary target/release/crab-headless
```

For **opt-in headed operation**, use the same binary in a guest with a running Wayland compositor, its private runtime directory, and the compositor's actual socket name:

```sh
env -u WAYLAND_SOCKET WAYLAND_DISPLAY=wayland-0 WPE_PLATFORM=wayland \
    dbus-run-session -- target/release/crab-headless --headed --agent --support-dir "$HOME/wpe-test"
```

The existing `CRAB_HEADLESS_HEADED=1` also selects this mode. WPE requires a nonempty `WAYLAND_DISPLAY`, the optional Wayland constructor exported by libWPEWebKit, a successful connection and a toplevel. Each view has a separate surface. Closing one from the compositor stops the service; use `close_tab` for normal tab retirement. Missing Wayland support fails closed. With neither opt-in the runtime always constructs a headless display. No Wayland development headers or additional pkg-config modules are required. Validate visible compositor pixels independently of WebKit snapshots.

The test checks the binary identity first. It consumes the discovery file only after the endpoint has written a complete line, and checks the service PID. It runs the [shared journey](../rust/crab-browser-core/src/journey.rs) using synthetic data URLs, verifies the post-click title, history, capture and close, then runs the Unix agent with an ephemeral loopback HTTP fixture. It checks discovery, tool names, a second connection's lack of page authority, navigation and waits, the title and text after native input, stale handles, unsupported requests, PNG data, tab closure and service shutdown. The interaction fixture verifies live controls, trusted key events, caret movement, editing effects, quiet intervals during and after input events, and a synthetic file read by the page. It also replaces an input during assignment and requires a non-retryable `outcome_unknown` without sending another event to the replacement. A separate wheel fixture checks event count, target and delta, then requires a 120-pixel change on a plain page with no snap points or nested scrollers. The session fixture disconnects an owner of two tabs and checks that a different owner can still act on its own original node. All fixture opens take a tab inventory before sending the action once. Only a typed `outcome_unknown` may be reconciled, and only in this exclusive service: the post-call inventory must preserve all old IDs and contain exactly one new ID. The original connection must then navigate it, verify completion on the same tab and URL, and read the expected URL and title. Each ambiguity is logged; the summary count covers the primary Unix connection. The deliberately interrupted upload is the only other expected ambiguity. The guest supervisor must independently verify that no descendants remain. The test uses temporary support directories; avoid personal profiles and production data.

## Reproduce the isolated Linux check

Use a disposable x86-64 Linux builder with Docker BuildKit, Cargo, `uv`, Python 3.11+ and the locked registry packages cached. The [context script](../rust/crab-headless/wpe/context.sh) copies the six browser crates and synthetic contract fixtures, drops unrelated desktop dependencies from a copy of the lockfile, verifies every registry package's name, version, source and checksum against `rust/Cargo.lock`, and vendors them offline. Keep this directory private. Only SDK and VM preparation require package network access.

From the repository root, run the following in a shell with `set -eu`. The VM has no network card or host mount. The two commands at the end boot fresh guests from the same binary carrier. Each creates a private home and a private network namespace with only loopback, starts a non-root D-Bus session, runs the Unix and stdio checks, then requires clean child reaping. Headed validation uses Weston inside Xvfb and inspects the X11 framebuffer separately from the browser screenshot. Each guest reports the network process separately from the sandboxed web processes. The service sets no-new-privileges before launching WebKit. The fixture checks each network process for that flag, the expected non-root identity, zero effective capabilities and a loopback-only device list. It reports seccomp mode and PID namespace depth separately. A network process may still lack the web process’s seccomp filter and nested PID namespace. This matches [WebKit’s network-process launch path](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/Launcher/glib/BubblewrapLauncher.cpp#L807-L811). Network isolation must be verified separately in the deployment environment. Keep the VM network adapter absent. After the service exits, guest PID 1 withholds the WebKit runtime in its disposable filesystem and requires a loader error with exit status 127.

```sh
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sh rust/crab-headless/wpe/context.sh "$work/src"
cd "$work/src"
suffix=$(basename "$work" | tr '[:upper:]' '[:lower:]')
sdk=crab-wpe-sdk:$suffix
vm=crab-wpe-vm:$suffix
carrier=crab-wpe-check:$suffix
for image in "$sdk" "$vm" "$carrier"; do
    if docker image inspect "$image" >/dev/null 2>&1; then exit 1; fi
done
trap 'docker image rm "$carrier" "$vm" "$sdk" || :; rm -rf "$work"' EXIT
docker build --target toolchain -t "$sdk" - <wpe/Dockerfile
docker build --build-arg SDK="$sdk" -t "$vm" - <wpe/vm.Dockerfile
sh wpe/build.sh "$sdk" "$carrier"
sh wpe/accept.sh "$vm" "$carrier" headless
sh wpe/accept.sh "$vm" "$carrier" headed
```

The carrier contains binaries, the fixture, guest scripts and a source manifest. It has no runnable system of its own. The [VM recipe](../rust/crab-headless/wpe/vm.Dockerfile) supplies that system. Match the SDK to the runtime; record the printed versions and digests. Debian sid and its package indexes move, so a fresh provision can change the toolchain and output bytes. Cargo builds and tests run without network access. On a non-Linux host the native WPE build steps are gated off even with all Cargo features selected. Running `crab-headless` with WPE requested on such a host explicitly refuses the engine mismatch.

## Check the opt-in runtime image

The [runtime recipe](../rust/crab-headless/wpe/runtime.Dockerfile) packages the WPE service on the same SDK base, including its build tools. It is for isolated engineering checks. Use it only with a trusted matching SDK and carrier. It omits the test fixture and the MCP client. The build checks the Cargo dependency graph, linked libraries and WPE symbols, rejects conflicting engine options, and checks that the runtime contains the expected helper processes and keyboard data.

To try the image, insert these commands **after** `sh wpe/build.sh "$sdk" "$carrier"` in the block above, before the cleanup trap runs. Run them on a disposable Linux machine. The probe exits after one launch. Keep its status and diagnostic.

```sh
runtime=crab-wpe-runtime:$suffix
if docker image inspect "$runtime" >/dev/null 2>&1; then exit 1; fi
docker build --network=none --build-arg SDK="$sdk" --build-arg CARRIER="$carrier" \
    -f wpe/runtime.Dockerfile -t "$runtime" .
trap 'docker image rm "$runtime" "$carrier" "$vm" "$sdk" || :; rm -rf "$work"' EXIT
docker run --rm --init --network=none --cap-drop=ALL --security-opt=no-new-privileges \
    "$runtime" --once --sandbox --support-dir /home/crab/support
```

The image runs as UID 10001 with `CRAB_WPE_NETWORK=loopback`. When this variable is set, the service accepts only `loopback` and requires `lo` to be the sole interface in `/proc/net/dev`. This preflight inspects the current namespace; the enclosing environment must maintain isolation. A standalone binary leaves this interface check off when the variable is absent. Both paths require no-new-privileges and the WebKit sandbox.

Container policies can prevent Bubblewrap from creating namespaces. Treat a refusal as a failed startup and keep the restrictions in place. A clean refusal demonstrates that the service stopped safely. Only a successful probe and a separate live endpoint check can establish runtime availability. The QEMU guests exercise the same browser executable in a separate userspace.

## Stabilization gate

Record the launch order, hashes and outcome for each guest. A candidate includes the fixture and guest scripts. Run one complete fresh guest in each mode before extending the sequence. Count only consecutive passes with identical source, fixture and executable hashes, ten per mode including the first pair. Stop at the first unsuccessful guest, preserve the full log and investigate. Any candidate change resets both counts. This is a synthetic engineering gate; independent acceptance and production deployment checks remain separate.

From the repository root, run `uv run --offline --no-project python -B scripts/wpe_acceptance.py LOG...` with complete logs in launch order. The [checker](../scripts/wpe_acceptance.py) checks that the first pair covers both modes, compares the four artifact digests and renderer settings, verifies the original document and input effects, reconstructs edit cadence, and requires both transports, sandbox evidence, teardown and a missing-runtime refusal. It also requires the loopback and no-new-privileges report for each group of network processes, the observation fixture’s loss and reset checks, and one cancelled transfer with no destination or received bytes. Use the checker from the same revision as the guest. Verify the host job history and guest image separately. A partial transcript or an interleaved pixel record invalidates the attempt even when the guest exits successfully.

Guests use `WEBKIT_SKIA_ENABLE_CPU_RENDERING=1` with Mesa llvmpipe for both modes of the GPU-less VM. [WebKit 2.54.6 reads this variable in its web process](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WebProcess/glib/WebProcessGLib.cpp#L215-L219) to disable accelerated buffers. `NAVIGATION_MS` gives the synthetic connection, tab, monotonic start time, navigation call duration and subsequent readiness wait in milliseconds.

The disposable guest also sets `GALLIVM_PERF=nopt` for Mesa's llvmpipe driver. Skipping optional LLVM shader optimizations reduces compilation work under QEMU's software CPU emulation (TCG). Check for `RENDERER llvmpipe skia_cpu=1 gallivm_perf=nopt` in each guest log. Keep this setting in the VM: unoptimized shaders can run more slowly on other workloads.

With this setting, ten consecutive guests per mode passed on the same browser binaries and fixture as the failed repeat. Across 210 synthetic navigations, the longest readiness waits were 3,191 ms headed and 3,173 ms display-free. The five-second deadline, resource limits and frame checks were unchanged. These measurements apply only to this VM.

The shared journey loads a data URL directly and then navigates to that URL again. An equal URL cannot identify a document. WPE's [headless timer](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WPEPlatform/wpe/headless/WPEViewHeadless.cpp#L115-L130) and [Wayland frame callback](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WPEPlatform/wpe/wayland/WPEViewWayland.cpp#L395-L403) acknowledge buffers without document tokens. The adapter waits for the first frame of a new view, including `about:blank`, and drains any outstanding first frame of a settled document before an explicit replacement. It tracks started, committed and rendered generations separately. The original ten-second load budget covers both sides. Native input preparation still has three seconds and requires the same generation and URL. Only the trusted event observer can confirm dispatch to the bound target.

`wait_for_navigation` can read `document.readyState` after a committed load finishes while the first frame is pending. Only the originating wait can reuse a complete reply, and only on the same tab, generation and URL. Success requires that reply and the current generation’s accepted frame before the caller’s deadline. The fixture allows five seconds. Each DOM read gets the smaller of three seconds and the remaining budget. The adapter checks expiry before starting JavaScript and again after the reply. An expired wait returns `timed_out: true` with the observed `is_loading` value. A frame may already be present when the DOM read expires, so `is_loading: false` alone cannot establish readiness.

The disposable guest enables `CRAB_WPE_SYNTHETIC_TIMING=1` on its synthetic agent services. Each `NAV_US` row gives monotonic microseconds, service-local view number, load generation, event, live view count and the applicable absolute deadline in microseconds (zero when unused). Group by guest and service phase before comparing view numbers. The trace includes commit, load finish, first accepted frame, DOM read start and end, expiry and close. A read ending can also mean cancellation. The trace contains no addresses, URLs or page content.

To diagnose a timeout, match the connection and tab in `NAVIGATION_MS` to the interaction or wheel trace, when available. Use the guest's monotonic clock to find the commit inside that navigation interval. Compare `loaded`, `read_end` and `frame` for the same service, view and generation. The client reports milliseconds; the native trace uses microseconds. A read can end through cancellation. A later frame on a replacement page cannot satisfy the original wait.

A separate service compares the wheel fixture’s 4,000 px surface with a 400 px variant and a 4,000 px variant with the scrollbar hidden. It reverses their order after adding two idle views. `PAINT_US` records variant, extra views, start and finish (including navigation), timeout and loading flags, ticks per second, then web-process CPU ticks for main, compositor-labelled and other threads. These aggregate counters can include process churn. `IDLE_PROBE` reports timeout and loading for a new one-millisecond wait on an already settled page. These read-only observations are separate from the original wheel page and its mandatory trusted input checks.

Each headed guest starts a cold Unix click without waiting for fixture pixels, then compares a separate service and fresh page whose first click follows an independent X11 marker observation. The page reports a random document ID and trusted down, up and click events on the original button. A read after `outcome_unknown` can show an effect; it cannot turn an unconfirmed action into an acknowledged success.

The interaction fixture records actual input-event times, focus and visibility in memory. It marks the stream once it observes 300 ms of input with no gap of 300 ms or more. The selector wait must observe that marker within five seconds before the busy measurement starts. It publishes them only after stopping the 40 ms timer so the measurement cannot satisfy the mutation observer. `QUIET_TRACE` identifies the synthetic client connection, tab, document, wait boundaries and largest observed gap, including the boundaries. A gap of at least 300 ms during measurement fails the cadence check. Reporting settlement during the busy phase also fails the guest. The stopped phase must settle under the same 300 ms quiet window and 1,000 ms deadline. The provider measures conservatively from the last changed reply to the start of a later unchanged sample, excluding that sample's return latency.

`WHEEL_TRACE` records the same synthetic connection label, tab and document, plus the trusted event's original hit, focus, visibility, location, delta and time. The application checks focus and the original hit across two animation frames. Its 2,400 ms event deadline starts when the listener is armed; native preparation and acknowledgement retain separate three-second limits. The guest still requires exactly one trusted tick, both observed offsets at `(0,120)` and no input on the readback.

## Scope and limits

The WPE build uses the existing `BrowserCore`, workspace, agent grant, policy, audit and endpoint. The main thread pumps GLib and owns the native views. Each service has an ephemeral WebKit network session shared by its tabs. Each agent connection must open its own tab before reading page content or acting. A disconnect retires that session’s tabs. Listing tabs refreshes idle timestamps only for tabs owned by that connection. Idle reclamation removes their ownership records; active tabs are exempt. Workspace inventory and the ephemeral network session remain shared across connections. The synthetic journey calls the core directly; agent navigation uses the agent's HTTP(S) parser. Treat every page-derived field as untrusted.

`tools/list` and `capabilities` must agree on the exact tool set. The current integration candidate exercises 25 names:

| Purpose | Tools |
| --- | --- |
| Discovery and workspace | `capabilities`, `list_windows`, `list_spaces`, `list_tabs`, `get_tab`, `get_active_context`, `list_profiles` |
| Tab lifecycle | `open_tab`, `navigate`, `close_tab` |
| Readiness | `wait_for_navigation`, `wait_for_selector`, `wait_for_content_quiet` |
| Main document | `get_page_text`, `get_element_handles`, `get_dom_outline`, `screenshot` |
| Interaction | `click`, `click_at`, `press_key`, `fill`, `select_option`, `scroll`, `scroll_into_view`, `upload_file` |

Each view registers a top-frame document-start user script in the same named world used for evaluation. In [WebKit 2.54.6](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/API/APIContentWorld.cpp#L91-L132), the lookup by name is weak. [User script registration](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/API/glib/WebKitUserContent.cpp#L31-L37) keeps the world alive across calls. Each document retains its own global object. A first `pageshow` preserves fresh handles; `pagehide` and back-forward cache restoration invalidate them. The adapter discards a disconnected node on lookup, even when its replacement has the same ID.

The isolated script world keeps up to 1,024 element references per document and returns at most 200 handles per scan. Before any native input the service requires a rendered buffer after document commit. Handle clicks recheck the live center point and send one primary WPE pointer click. The adapter waits for a trusted click on the original node’s event path and lets synchronous page handlers finish before returning. If delivery cannot be confirmed, it reports `outcome_unknown`. Check the effect with a fresh read before taking any further action. Text is bounded to 32 KiB without continuation. Capture uses asynchronous PNG encoding and returns an inline viewport image. The quiet wait samples a document-local mutation revision and bounded text projection with a host monotonic clock. Input, change, pagehide and pageshow events advance that revision without reading field values. A silent property assignment can still go unnoticed. Quiet indicates a sampled interval, not a complete event history. The service pumps GLib while waiting for loading, evaluation, snapshot and PNG encoding callbacks. A slow operation can outlast an MCP budget; inspect the tab before retrying a timed-out action.

The WPE implementation supports a subset of the common catalog's argument combinations. Use `diff: "none"` for actions; this adapter supplies no change diff. It checks actionability immediately and does not retry or retarget.

- `fill` replaces a visible enabled text, search, telephone, URL or email input or textarea. It excludes password/file fields, marked payment and credential controls, rich editors and pickers. `select_option` accepts one handle or unique selector and one value or normalized label. Both use native DOM properties and programmatic input/change events in the isolated world, verify the synchronous result, and omit values from receipts. They do not synthesize trusted typing.
- `click_at` accepts one primary click on a direct canvas, button, link or role-button hit. `press_key` revalidates the original node and its focus, requires a matching trusted down/up pair and rejects modifiers. Enter also works on buttons. Ordinary text fields support unmodified Home, End, ArrowLeft, ArrowRight, Backspace, Space, lowercase ASCII letters, digits, period, comma and hyphen. Tab, shortcuts, shifted characters, rich editors and protected controls remain unavailable.
- `scroll_into_view` centers the exact live handle. `get_dom_outline` limits node count, scan length and serialized size, with direct text only.
- `scroll` targets the center of the viewport. The adapter installs a listener, waits for two animation frames, and rechecks the original hit. It sends one precise wheel tick and ends the gesture at the same input timestamp. A one-millisecond separation caused large overshoot on the test page; [WebCore computes a velocity from that interval](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebCore/platform/ScrollAnimationKinetic.cpp#L135-L154). A trusted event must match the target, position and delta. The adapter samples top-document offsets at the first document scroll event or after 600 ms, whichever comes first. They may still change; a nested scroller, cancellation or document edge can leave them unchanged. Zero deltas read offsets without sending input. An unconfirmed dispatch is `outcome_unknown`; never replay it.
- `upload_file` requires the existing `upload:file` grant and an owned tab. Place only intended files in the private support directory's `agent-uploads` inbox. Provide a plain name and a selector matching one enabled main-document file input. The service refuses links, multiple hard links, non-regular files and files over 1 MiB. It passes bytes as an isolated function argument, assigns a DOM FileList on the bound input and checks the same File object through input and change events. The page receives the file contents. Selection does not prove submission to a server. The native chooser stays disabled.

### Reading the observation record

For an owned tab, `get_page_text` includes `observation` from the isolated main document. A missing or `null` record means observation is unavailable. The object contains:

| Field | Meaning |
| --- | --- |
| `scope`, `document_id` | `main` and an opaque identifier for this observation period. Navigation and restoration from the back-forward cache start a new period. |
| `child_contexts` | Current count of direct child browsing contexts. It gives no frame IDs or permission to inspect them. |
| `script_errors` | Count of trusted `ErrorEvent` signals targeted at the top window. Page code can cause these errors. |
| `seen`, `recent`, `dropped` | Total recorded events, the last 16 in order, and the cumulative count evicted for this period. Entries contain only `kind` and `trusted`. |

The observer records `input` and `change` events, including synthetic ones, and qualifying errors. Browser trust describes how the event was dispatched. It does not establish who initiated it or whether a task succeeded. The record omits messages, field values and child-frame contents. Page text itself remains untrusted and can contain sensitive information.

Compare reads only within the same authorized tab and `document_id`. If `seen` advanced by more than the length of `recent`, some intervening events are unavailable. Reading again does not clear `dropped` or recover lost events. After a gap, inspect the current state with a fresh authorized read. Stop if authority or identity changed, and never automatically repeat an action whose outcome is uncertain. The observer cannot detect silent property assignments or provide a complete console history.

Selector and quiet waits are bound to the call and settled document generation. The shared endpoint withholds completed reads after the provider deadline or operator stop. An action that may already have run can return `outcome_unknown`, including a tab close. Shutdown cancels outstanding waits and retires session authority.

### Remaining tools

Three tools remain outside the candidate:

- `get_console`: the [page-level console signal](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WebProcess/InjectedBundle/API/glib/WebKitWebPage.cpp#L620-L639) lacks document and frame identity. A main-world wrapper can be altered by the page and misses engine diagnostics. Require a trusted producer that stamps the originating frame and document at emission, bounded records with explicit loss reporting, and tests for child frames, navigation, late messages and session teardown.
- `list_frames`: [UI-process evaluation](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/API/glib/WebKitWebView.cpp#L4515-L4534) uses the main frame. A web-process extension can obtain [frame IDs and world-specific contexts](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/WebProcess/InjectedBundle/API/glib/WebKitFrame.cpp#L127-L260). Before exposing a tree, verify parent and owner identity across processes and origins, generation invalidation on detach or navigation, and per-frame authority. Input also needs viewport translation, hit tests at each boundary and an exact frame-local trusted receipt. DOM iframe attributes alone cannot provide those guarantees.
- `list_downloads`: keep cancellation until an explicit transfer policy exists. Bind the [initiating view](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/API/glib/WebKitDownload.cpp#L674-L694) to a live owner, reject orphan transfers and handle [destination and terminal signals](https://github.com/WebKit/WebKit/blob/wpewebkit-2.54.6/Source/WebKit/UIProcess/API/glib/WebKitDownload.cpp#L256-L310). Require private generated destinations, no overwrite, quotas, verified regular files and a bounded session ledger. A failure also emits `finished`; preserve the failure. Exercise cancellation, hostile suggested names, late callbacks, teardown and cross-owner refusal.

For deployment, isolate each workload in a disposable VM without host mounts, ambient credentials or unrelated sockets. Keep the dedicated non-root account and WebKit sandbox. Enforce inbound denial and outbound destination policy outside the guest, including DNS resolution, redirects and private, link-local and metadata addresses. On the actual deployment image verify allowed and denied synthetic traffic, record controls by process role and confirm clean teardown. The NIC-less engineering guest cannot establish those external guarantees.

Subframes, full-page capture, persistent profiles and identity overrides remain outside this build. The adapter cancels downloads and file choosers and denies permission prompts. The default container assumes Chromium; do not replace its binary with this test artifact.

A default switch still requires full Linux parity, including headed operation, observation and recovery semantics, isolation, revocation, redirect and transfer policy, crash handling and verified cleanup.
