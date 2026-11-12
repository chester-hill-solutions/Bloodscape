# Rune framework assessment — 2026-11-11

**Purpose:** evidence for Crab's Rust UI migration plan. The original assessment below used source inspection; no build or GUI test ran during that research pass.

**Subsequent runtime evidence:** the [isolated live probe](../spike/rune-cef/README.md)
has since built Rune and hosted a real windowed CEF page, including trusted input
and graceful shutdown. A subsequent prototype-local native bridge now exposes
both AX trees and passes native actions/focus/hit testing; full VoiceOver and
broader native composition remain unvalidated. The source findings
below remain the original assessment; use the probe report for runtime claims.

**Pinned upstream:** [`cfd4340f700f4534bfd56af4923cde925a512682`](https://github.com/anomalyco/rune/commit/cfd4340f700f4534bfd56af4923cde925a512682), `dev`, observed 2026-11-11 at 16:47 UTC. All source links below refer to that revision. Rune explicitly calls itself pre-release and instructs applications to pin a `dev` revision; it does not accept public pull requests and directs changes through issues. Treat a local patch queue as an owned dependency, not an upstream merge promise. [Root README](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/README.md).

## 1. What Rune actually is

Rune implements native GPU-rendered UI in Rust. A typed `AppSpec<State>` supplies initialization and a `view(&State, &mut Cx<State>) -> El`; keyed elements describe the layout and event handlers mutate application state. The minimal example has ordinary Rust state and a Rust view, and drives it directly through `Runtime` in a test. A JavaScript or webview presentation layer is not required for a native application. [Hello example](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/examples/hello/src/main.rs).

The dependency architecture includes winit 0.30.13, wgpu ~30.0.1, Taffy 0.15, Parley 0.12, swash and platform integrations. The current default features include `accessibility` and `metal-backend`; macOS apps use Rune's own Metal backend by default through wgpu's custom backend, with an opt-out to wgpu. Describing the current macOS implementation as merely wgpu-on-Metal misses this newer backend. [Crate manifest](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/Cargo.toml).

Rune's standard native `App` creates a winit event loop, sets `ControlFlow::Wait`, and enters `run_app`. Its multi-window hosts share that loop. Native UI work and queued application updates execute on the UI thread; workers can wake it through handles. This architecture does not justify moving CEF callbacks or native view access to a worker thread. [Event loop source](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/event_loop.rs), [window hosts](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window.rs), [app lifecycle documentation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#app-lifetime-apprs-for-apps-that-outlive-their-window).

## 2. Reusable UI capabilities

`rune-kit` provides themed buttons, switches, checkboxes, input fields, multiline text, comboboxes, menus/popovers, dialogs, progress, toasts, virtual lists, trees and tables. Its shell provides a collapsible/resizable sidebar, toolbar, optional inspector, row renaming/reordering, keyboard navigation and reduced-motion handling. These are useful primitives for Crab, but the shell examples are agent-chat app layouts rather than a complete browser. Reuse primitives with Crab's own tokens and workflows; do not assume the supplied shell automatically hosts Chromium. [Kit README](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune-kit/README.md).

Rune supports text selection, copy/cut/paste, undo/redo, IME preedit, rich-text editing and secure fields. Standard winit hosts map native `Ime::Preedit`, `Commit`, `Enabled` and `Disabled` into the runtime and set the IME cursor area from runtime geometry. These are implementation evidence, not proof of correct Japanese/Chinese composition, dead keys, RTL or assistive input across a mixed Rune/CEF responder hierarchy. Exercise those on a live Mac. [Text field docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#text-fields), [native event translation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/events.rs), [IME/clipboard platform sync](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/platform_sync.rs).

Rune supports both vertical and horizontal scrolling, virtualization, stable keys and semantic focus groups. Virtual accessibility exposes mounted rows and the total/index metadata, so Crab should deliberately test keyboard and screen-reader reachability for rows outside the visible window. [Core docs, scrolling and accessibility](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md).

## 3. Accessibility is implemented, with an important host boundary

The default `accessibility` feature wires AccessKit to NSAccessibility on macOS, UI Automation on Windows and AT-SPI on Linux. Roles, names, values, selected/expanded/checked states, field selection, actions and live regions are supported. Kit components have semantic tree assertions and golden files. Headless runtime trees and actions are useful tests; they do not replace testing native assistive clients. [Feature/dependencies](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/Cargo.toml), [adapter implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/a11y/mod.rs), [kit semantics](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune-kit/README.md#accessibility).

The macOS adapter subclasses winit's content `NSView` at runtime. It rejects an already observed view whose reported and actual classes differ. The adapter construction API is currently internal and takes a winit window. A CEF child view has its own accessibility hierarchy, so preserving both trees, focus and hit testing in a mixed host is a required integration spike. It is not proven by Rune's own AX tests. [macOS adapter](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/a11y/macos.rs).

Rune includes an actual macOS integration executable that asks AppKit for accessibility children and invokes an accessibility press. It runs only when `RUNE_GUI_TESTS=1` in a logged-in GUI session; routine CI therefore must not be interpreted as evidence that all native AX tests ran. [Native AX test](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/tests/accessibility_macos.rs).

**Documentation caveat:** the final “Differences from PLAN.md” paragraph in the core README still says no AccessKit and vertical-only scrolling. That conflicts with its current dedicated sections and the shipped adapter/dependencies. The implementation and dedicated current sections take precedence in this assessment. The footer also describes the earlier wgpu-only Metal architecture. [Core README](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#differences-from-planmd).

## 4. Native embedding: two different directions

### Standard Rune host exposing native handles

`App::on_window`, `WindowSpec::on_created` and `WindowHandle::with_raw_handle` provide hooks into a created native window/view. `with_raw_handle` borrows the handle while alive; the documented contract forbids retaining an extracted pointer beyond its callback. These hooks are promising for creating/reparenting a CEF native child inside the callback and subsequently using Crab-owned handles, but no CEF child-host contract is demonstrated in the inspected sources. Safe native-view lifetime, reparenting, focus and resize behavior still need to be designed. [Raw-handle implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/handle.rs), [multi-window docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#multiple-windows-and-overlays).

Rune's standard host owns winit initialization and the event loop. For Crab's existing CEFApplication subclass and external message pump, the compatibility question is real: validate NSApplication creation order, application/delegate requirements, event dispatch and nested modal loops before selecting this route. The Rune source establishes ownership, not a confirmed CEF conflict or a confirmed solution. [Standard event loop](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/event_loop.rs).

### Embedded Rune inside an existing AppKit host

Apple-only public `platform::embed::LayerHost` accepts an externally owned `CAMetalLayer`; its documented use includes AppKit, UIKit and SwiftUI views with their own window/event loop. It exposes `runtime_mut`, `resize` and `frame`, and returns whether to keep ticking plus the next timer deadline. Thus a thin native host can retain Crab's proven application/event loop while Rust draws its UI. The unsafe contract requires the layer to outlive the host and surface creation/presentation on the permitted UI thread. [Embedding implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform/embed.rs), [Apple-only export](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform.rs).

This path is a renderer/runtime integration surface, not a complete AppKit control wrapper:

- `LayerHost::frame` cancels pending native popup menus and refuses native file dialogs as unsupported in embedded views.
- It sets OS drag support false and flushes an in-memory clipboard path.
- It does not install Rune's normal winit AccessKit adapter or perform normal host IME/cursor/secure-input synchronization.
- Its caller therefore owns native event translation, text-input-client/IME integration, clipboard, menus/dialog dispatch, drag and drop, assistive adapter integration, timers, lifecycle and focus. Some work can reuse existing Crab AppKit paths, but must be explicitly scoped and tested.

These limitations are directly visible in the embedding implementation and the normal host synchronization paths. [LayerHost](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform/embed.rs), [normal host sync](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/window/platform_sync.rs), [AccessKit adapter](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/a11y/mod.rs).

### NativeSurface is not a CEF NSView widget

`NativeSurface` accepts CPU pixel planes, macOS pixel buffers or Windows shared textures and renders those frames in painter order. It was built for video/shared image sources. It does not host an interactive AppKit child view or supply Chromium focus, IME, popup, drag/drop or browser accessibility. It could be one ingredient of a separately designed CEF offscreen-rendering path, but it does not make that path complete. [NativeSurface source](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/native_surface/mod.rs).

**Consequence for overlay design (inference):** Rune-drawn overlays will not automatically appear above a native CEF child view. Keep browser chrome and native page slots as explicit sibling regions; spike floating omnibox/palette/permission overlays with native layering or a separate overlay host. Test modal hit-test blocking and AX isolation as well as visible stacking. Rune's element clipping and renderer painter order do not themselves clip or reorder another native view.

## 5. Native services and platform coverage

| Service | Evidence at pinned revision | Crab implication |
|---|---|---|
| macOS, Windows, Linux and web | Root README advertises all four; standard shell has platform backends. | macOS-first delivery is appropriate. Cross-platform availability does not establish Crab parity. |
| Native app menu bar | Rust `MenuItem`/`set_menu` install custom items on macOS; Windows/Linux return `Unsupported` outside headless. | Preserve Crab command IDs and dynamically enabled/check states; plan platform-specific alternatives later. |
| Native popup/context menu | macOS NSMenu and Windows TrackPopupMenuEx supported; elsewhere unsupported with fallback expected. | Test native menus over page slots and during message-pump activity. Embedded LayerHost requires its own bridge. |
| Open/Save/folder picker | Optional `native-file-dialog` feature; rfd on Mac/Windows and XDG portal on Linux. | Async callbacks must carry request/session generation; no blocking main-thread waits. CEF-owned dialogs remain CEF service decisions. |
| Multi-window lifetime | One winit loop, per-window retained runtime, shared GPU device and separate text/render state. | Good primitive; profile/window/workspace identity and browser close ordering remain Crab responsibilities. |
| Clipboard/IME/drag | Standard native host supplies integrations; embed bypasses several. | Treat host choice as a major scope decision. |

Sources: [root README](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/README.md), [native menu implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/native_menu/mod.rs), [core documentation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md), [embed implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform/embed.rs).

## 6. Verification, build and dependency implications

Rune exposes headless rendering to PNG, element/accessibility tree dumps, scripted pointer/key/type/paste/scroll/menu/dialog actions and direct `Runtime` tests. Use them for deterministic browser chrome state fixtures, keyboard routes, selection and layout. They cannot establish native child-view stacking, real CEF trusted input, native screen-reader traversal or AppKit quit behavior. [Hello test](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/examples/hello/src/main.rs), [tooling docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md).

The checked-in CI workflow runs Rune and Rune Kit tests on macOS, plus a source file-size check on Ubuntu. It does not supply an end-to-end browser integration or broad live desktop matrix for Crab. The docs describe Windows overlays as cross-compiled/clippy-checked; do not turn that into a universal claim about Windows runtime testing elsewhere. [Workflow](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/.github/workflows/macos-tests.yml), [core docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md).

The root workspace uses a patched `wgpu-hal` directory and explicitly says dependent applications must repeat the patch at their own workspace root, since dependency patches do not propagate. Any Crab pilot must resolve this from the exact pinned source/vendor files and document reproducible builds, rather than copying just `rune = { git, rev }` and assuming all platforms work. Rune's own toolchain file pins Rust 1.99.1. [Workspace manifest](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/Cargo.toml), [toolchain](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/rust-toolchain.toml).

Rune itself is MIT; its README notes embedded Inter is OFL. Preserve license notices and audit selected dependency/asset notices in the shipping bundle. This is a build inventory task, not evidence of a licensing barrier. [License](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/LICENSE), [text docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md).

## 7. Recommended evidence gates for Crab

1. **Host/event-loop spike first.** Preserve windowed CEF. Try standard Rune+winit with CEFApplication, testing startup ordering, external pump, native child attachment, real trusted key delivery, menu/modal loops and complete CEF shutdown. Record a reproducible pass/fail and the smallest upstream/local changes required.
2. **Embedded fallback spike if necessary.** Retain a minimal AppKit/CEF host and render one Rune chrome region using LayerHost. Implement an omnibox, not a static label: composition, selection, native clipboard and accessible text input force the hidden scope into view. Inventory missing embedded-host services with explicit owners and estimates.
3. **Two native page slots plus floating chrome.** Validate Retina/non-Retina resize/move, clipping, drag capture, fullscreen, pane focus, tab detach/reparenting and palette/permission overlays over CEF. Include screen-reader movement between chrome and page. This gates production shell selection.
4. **Choose the host once evidence exists.** The preferred end state can be Rust application/UI logic with a thin native interoperability shim. Retaining Objective-C/AppKit FFI is compatible with a Rust-driven UI. Replacing every native primitive is not a prerequisite.
5. **Keep OSR separate.** Only open offscreen Chromium rendering if the native-view approach fails the gates and a dedicated investigation covers trusted input, compositing/copy cost, popups, accessibility, file drag/drop, IME and automation behavior. Rune's pixel import API is insufficient evidence to preselect it.
6. **Pin, isolate and retest.** Wrap Rune in a small Crab UI layer, use semantic tokens and shared command/presentation state, keep a bounded patch queue, and rerun native compatibility checks on each upstream revision update. Keep the current Swift UI executable available until the Rust shell passes real browser acceptance.

These are recommendations from source inspection, not claims that any integration route already works.
