# Vendored Blood Native Kit runtime

These packages are vendored from the CrabScape fork of Blood Native Kit,
https://github.com/wra-sol/native-kit (forked from
https://github.com/danielwh2/native-kit), at commit
`047fec45c955f7caba301b33c85e6acf3cf4f41e` (MIT, see LICENSE; original copyright danielwh2).

Only the runtime packages needed to embed the native WebKit browser and media
capabilities in CrabScape are kept here: `contract`, `web`, `media`,
`registry` and `runtime` (`kit`). They are workspace members so Blood's
native link step can see their C/Objective-C sources.

Fork improvements carried here:

- `preview_status` can query WebKit playback and reports live progress, back
  and forward availability and zoom. `preview_mute` uses the public media
  suspension API. The native contract type-checks both boolean arguments.
  `preview_reload` accepts `fromOrigin` for WebKit’s end-to-end cache
  revalidation. The browser and Agent `ignore_cache` option use the same API.

- The host can create a tab with the same WebKit configuration, profile and
  script as `preview_open`, attach its view to a browser pane and then start
  navigation. Restoring windows never waits for a remote page to finish.
  The embedded view class comes from the AppKit host, so the browser can
  extend the native WebKit menu without exposing menu actions to callers.
  The 32-view limit applies to `preview_open` and automatic pop-ups. Only
  the native host can open more views, as the person selects browser tabs.

- `BNKNavigationHost` lets the embedded view handle link actions received
  through either WebKit delegate. The browser decides whether to create a
  managed destination. WebKit gets no unmanaged child view. The host tracks
  top-level `WKNavigation` objects to distinguish successful redirects from
  failed, cancelled, superseded and download-only requests. Cancellations
  retire the matching load quietly. The host receives a failure category or
  a content process termination notice without consuming the provider’s
  navigation event queue.

- Host-only helpers report Unix peer identity and process start times, and
  pump offscreen WebKit between requests. Main-frame navigation events
  distinguish a policy block from a load error; title changes are observed
  even after navigation finishes.

- `preview_set_proxy` scopes a shared tab call to the local UI socket, tab,
  profile, origin, session, generation, share time, page revision and access
  (`observe`, `read` or `write`). The UI validates the live grant on dispatch
  and reply. `BNKMainDocument` identifies the isolated WebKit document. A
  shared mutation checks its address, focused editor and text selection in
  the renderer. Embedded views never acquire a window for native input.
  Shared snapshots omit diagnostics; console reads exclude network events
  and the host clears the previous document’s console at navigation commit.

- `preview_wait_for(sample: true)` returns a single bounded observation and
  the tab status together. During provisional navigation or an unresponsive
  renderer the document observation is null. The host owns the overall
  deadline. Quiet samples include an isolated document ID and mutation
  generation so the host can restart its own clock when either changes.
- `preview_frames` registers documents in the isolated client world and
  addresses each with a WebKit frame token and a separate random ID. The
  bounded tree uses the live hierarchy of browsing contexts. Snapshots,
  waits, rendered text and input accept `frameId`. Native input validates
  each embedding and rechecks the leaf document before delivering a click.
  The AppKit host supplies `sharedOrigin` from the live grant.
- An embedded host can call `setEdited` in the isolated frame hook.
  `BNKEditedDocuments` returns an in-memory snapshot of revision tokens
  for affected live documents. It accepts no field names or contents and
  has no preview tool. A failed provisional navigation keeps the markers;
  retiring a frame removes its marker.
- `preview_text`: bounded, UTF-8-byte-limited rendered body text with
  `truncated` and `totalBytes`.
- `preview_zoom`: set/query WebKit page zoom (0.25 to 4.0); status reports
  `zoom`.
- `preview_stop`: stop the current page load.
- Richer `preview_snapshot` interactive elements: `id`, `htmlName`, `href`,
  `className`, `value`, `editable` and `inViewport`.
- `preview_act` can verify a bound password field without a value, then
  recheck the exact document, URL, field and visibility during delivery.
  The isolated world remembers protected nodes across Show Password changes.
  Snapshots and field reads suppress their values.
- Ordinary `type` and `select_option` actions return a field receipt from
  the original node after its handlers run. Selection checks compare the
  actual option nodes. Protected fields omit value evidence. The saved-login
  probe and delivery keep their boolean reply.
- Pointer, key and wheel input reports a bounded observation from the
  isolated document alongside the tab status. `preview_act` accepts a point
  and a document-bound locator together for a guarded click. The native
  responder uses the original frame and a one-use acknowledgement, checks
  navigation, download and dialog events without draining the queue, and
  leaves blocked or inconclusive actions to the caller. A hidden child frame
  gets up to two seconds to acknowledge a click or key. Both observation
  timers start at the trusted event so timer coalescing never adds another
  interval. No input is repeated. Observations contain no field or selection text.
- `preview_wait_for` with `sample: true` checks one isolated document at a
  time. `title`, `url` and `text` compare substrings. `field_value` takes
  the selector in `value` and the comparison string in `expected`, and
  shares the protected-field rules and value format with `get_field`.
  `row_count` distinguishes one table's own body rows from a missing table.
  The host compares counts and enforces the deadline. A probe returns its
  document ID and observation flags, never the field value.
- `preview_act` supports `point`, `check` and `set_field`. The latter two
  pass a selector and value as separate arguments to the isolated action.
  Native markers draw a fixed caption at the last click, visible field or
  requested point. They travel with their `WKWebView`. Frame translation
  for presentation never scrolls. A document-bound ticket prevents a late
  reply from redrawing the marker after the person has cleared it.
  Confirmed scrolls retire the previous target before the reply, including
  in hidden views where WebKit can delay movement events. A late scroll
  reply cannot clear a newer target.
- `preview_secret_list` optionally limits metadata to one account.
  `preview_secret_set` supports create-only writes and checks Data Protection
  Keychain availability before requiring user presence. The adapter refuses
  ambiguous matches and never retries a denied read against another store.
  [Sign-in](../SIGN-IN.md) describes the host's consent and profile rules.
- `preview_capture` accepts `maxSize` to downscale the longest edge.
- Offscreen downloads use the `preview_open`/`preview_set_downloads` directory
  and the existing `download.started/finished/failed/canceled` events.
  Embedded views use `BNKDownloadHost` to resolve the folder at response
  time and receive events directly, independently of `preview_events`.
  `preview_download_status` reports active transfers. `preview_cancel_download`
  requires the transfer ID; a reused path cannot cancel another transfer.
  WebKit writes to a mode-0700 staging folder. Open folder descriptors bind
  cleanup to that transfer, and `renameatx_np` with `RENAME_EXCL` publishes
  a complete file without replacing an existing destination.
- Native surfaces: `preview_dialog` / `preview_dialog_resolve` / `preview_surfaces` /
  `preview_cancel_surface` expose tab-bound JS dialogs, a person-owned
  file chooser and HTTP password challenges. For pending leave decisions,
  Stay comes first and only an explicit Leave approves. The public macOS
  WebKit API does not guarantee a before-unload callback on view disposal.
  Proxy authentication and client certificates cannot open a password sheet. Requests
  stay pending until deliberate review. `BNKPageRequests` exposes only an ID,
  type and origin to browser chrome. `BNKReviewPageRequest` requires a visible
  key window in the active app. A reply requires the original window or its
  sheet to be key. A different window, minimization or deactivation cancels
  the response without delivering form input, files or a permission grant.
  Replacement, cancellation and page lock clear callbacks before returning
  to WebKit, so late answers cannot apply twice.
- WebKit camera, microphone and location (macOS 27+) share a person-owned
  decision sheet. The private in-memory scope and persistent profile UUIDs
  are separate. The native host can inspect and forget saved decisions.
  The agent surface can report or dismiss a request, never grant one.
- `select_option` matches exact labels or values and supports `accumulate` on
  multi-selects.
- The media deprecation warning is localized with a clang diagnostic push/pop
  around the legacy sample-cursor helper instead of suppressing the whole file.

- `preview_person_turns` uses the authenticated local UI channel to deliver
  explicitly addressed private conversation snapshots in memory. It grants no
  live tab access and exposes no WebKit operations.
- Host-only store helpers in `runtime/native/files.m` bound reads to regular
  files, distinguish missing from unreadable data and install recovery copies
  without replacing existing files. The UI and permission store use the same
  mode-0600 atomic writer. AppKit swaps a reply into an existing empty
  file. Once the provider removes that file, a late reply cannot recreate it.
  `BNKDismissPrivateReply` atomically moves an existing empty private reply
  slot to `.cancelled` without replacing an existing marker or recreating a
  slot the provider has already removed.
  Replies are capped at 262,144 UTF-8 bytes in both the composer and native
  fill primitive; failed or stale writes leave the person's draft untouched.
- The host's transient buffer is POSIX shared memory, mode 0600, with two
  4 MiB slots. Blood serializes access under the workspace lock. The last
  process unlinks it; the first process always discards a leftover object
  after an unclean exit. The lifetime lock itself never contains data.
