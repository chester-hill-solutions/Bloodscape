# CrabScape's pinned CefSwift snapshot

Upstream: <https://github.com/Rajaniraiyn/CefSwift>

Version: `0.1.0`; revision: `2dca11e38e5cf12309bb867cb727362d7fb080e8`.
This is a complete source snapshot of the clean SwiftPM checkout at that revision, excluding Git
metadata and generated caches. Upstream's LICENSE and CEF license/header resources are preserved.
The root Swift package uses this local package so these fixes survive clean builds and dependency
resolution. The CEF binary manifest remains unchanged.

Local patches:

1. `Sources/CefKit/CefProfile.swift`: put named persistent profiles directly under the root cache.
   The pinned Chrome runtime rejects `root/Profiles/name` and silently creates an off-the-record
   profile. Profile tests now assert the direct-parent invariant. See
   <https://github.com/chromiumembedded/cef/issues/3930>.
2. `CefProfile.prepare()` reports unavailable isolated contexts and filesystem failures.
   Both factories in `Sources/CefKit/CefBrowser.swift` resolve the requested profile before creating
   a CEF client. An unavailable isolated context returns the existing inactive browser wrapper
   (`id == -1`) and logs the error. Failures never pass nil to CEF or select the global profile.
3. `Sources/CefKit/BrowserClient.swift`: mark the eleven immutable handler getter callbacks
   `@Sendable`. CEF calls these getters from non-UI threads; they recover the owner, read pointers
   already declared `nonisolated(unsafe)`, and atomically retain the handler. The explicit closure
   annotation avoids inheriting `makeClient()`'s main-actor isolation. Mutable browser callbacks
   retain their existing main-actor routing.
4. Persistent windowed browsers use CEF's asynchronous creation API because Chrome profile
   initialization can outlive the synchronous factory. The existing pending-browser adoption path
   serves both windowed and offscreen creation. A close requested before adoption is remembered and
   closes the native browser as soon as it arrives. The pending wrapper retains its parent view
   until adoption so closing a tab while the profile initializes cannot leave a dangling native parent.
5. Pending browser creation retains the latest explicit navigation until raw-browser adoption.
   Stop replaces a queued load, and close or factory rejection cancels pending navigation. This
   applies to persistent windowed and offscreen factories; a cold profile cannot silently drop an
   immediate `load` call. Back, forward and reload still require an existing browser/history.
6. The native before-close callback passes the closing browser's identifier to its wrapper.
   Popups that share a client cannot unregister or invalidate their opener when they close.
7. Embedded windowed browsers complete accepted closes by removing their own native child view
   after `DoClose` returns. Before-unload handling still runs first; CEF no longer attempts to close
   the application's shared window or waits forever for an unmounted background view's window.
   Final application termination is deferred until the last `OnBeforeClose` callback returns, and
   browser-registry readiness is checked again before CEF shutdown. The real quit-and-relaunch
   fixture verifies process exit, archive restoration and the last edit across both processes.
8. Final shutdown is scheduled through the native run loop, outside the main dispatch queue.
   Chromium's synchronous shutdown can run a nested native loop that needs main-queue cleanup;
   calling it from a main-queue block deadlocks that work, especially on a quick quit after
   relaunch. Empty-registry quits use the same path. A regression exercises nested-loop cleanup;
   the packaged probe requires natural process exit on every run and captures a sample on a hang.

9. `Sources/CefKit/BrowserClient.swift` + `Sources/CefKit/CefFileDialog.swift`: implement
   `cef_dialog_handler_t.on_file_dialog`. The pinned snapshot had no file-dialog hook at all, so a
   page-triggered `<input type=file>` or `showPicker()` had no defined handling. The new delegate
   method returns `true` when the app presents the chooser; otherwise CEF's default is unchanged.
   The callback wrapper owns the CEF reference and treats an empty path list as cancel.

No feature APIs, CEF binaries, public browser inputs or renderer policy have been replaced.
Remove this snapshot after an upstream release includes equivalent fixes, then rerun profile
persistence/isolation and native-input smoke tests before restoring the remote package dependency.
