# Native controls — implementation and acceptance

The session-8 follow-up and current request make native UI a first-class page interaction.
Baseline scratch CEF reproductions: an alert lets `click` return but blocks the next read; opening
a select then sending `press_key` also stops responding. Both exceed a five-second raw MCP deadline
(`/private/tmp/crab-native-{alert,select}-red.log`). No authenticated site or external CDP is used.

Ranked causes: app-wide synchronous `NSAlert.runModal`; keyboard input clicking the select first;
missing native-dialog lifecycle/identity above CEF. The implementation keeps these separate:

1. Tab-bound asynchronous alert/confirm/prompt/before-unload presentation, opaque dialog identity,
   one-shot response and reset/close invalidation. Read and resolve through the existing tab authority.
2. Direct selection by exact visible label or value, using a live handle or selector in one document.
   Refuse ambiguous/disabled choices before changing anything; report element-only verification.
3. Expose native picker type in element metadata. Agent pointer/key input must not enter an opaque
   native picker: route selects to semantic selection, date/color fields to field writes, and file
   pickers to the person. Custom ARIA comboboxes retain ordinary input.
4. Native CEF fixture for dialogs, selection, disabled/duplicate options, frames and subsequent
   responsiveness. Controller/wire regressions cover ownership, observer denial and stale identity.

No new helper rows. File chooser, print, authentication, OS permissions and passkeys remain
person-owned; this work does not auto-accept them or claim a generic OS-dialog automation API.
## Delivered

- `get_dialog` / `handle_dialog` cover alert, confirm, prompt and before-unload, including Unicode,
  cancel, stale IDs and navigation reset. Dialog messages remain page content. Responses require
  current page authority and are denied to observers before ownership acquisition.
- Sheets follow the tab's containing window and dismiss on rehosting/reset without answering an
  obsolete callback. Background dialogs stay pending without foregrounding a window. A person
  response invalidates pending page assumptions; a shared tab requires a fresh read afterward.
- `select_option` accepts a current handle or CSS selector, an exact label or value, and optional
  frame. Disabled/ambiguous choices fail before mutation. Multi-select selection is replaced with
  one choice. Output is bounded and explicitly verifies only the element selection.
- Native select/file/date/time/color metadata is returned with handles and point reads. Pointer/key
  calls route known native pickers to semantic selection, field writes or person file selection.
  Custom ARIA comboboxes remain clickable. Field/select handlers that open a dialog release their
  tool promptly with an interrupted-action error. The page handler may resume after the dialog is
  answered: it has not been cancelled and must not be retried blindly.

## Validation and limitations

- The signed separate debug bundle is `dist/CrabScape-Native.app`. The normal app and external relay
  were not stopped or replaced. Bundle log: `/private/tmp/crab-native-bundle.log`.
- `python3 scripts/native-controls-smoke.py --app dist/CrabScape-Native.app` passes real CEF native
  picker routing, ordinary custom combobox clicks, label/value selection, empty values, duplicates,
  disabled options/groups, alert/confirm/prompt accept/cancel, stale IDs, interrupted selection,
  cross-origin frame selection, before-unload stay/leave and subsequent page responsiveness.
  No CDP or HTTP agent transport is enabled. Evidence: `/private/tmp/crab-native-controls-v9_5pxu4`,
  log: `/private/tmp/crab-native-smoke-1.log`.
- The first broader cooperation run failed its single zoom-selector probe (`No baseline target`)
  while the full unit suite was also running: `/private/tmp/crab-coop-handoff-gi1m7e1y`. The same
  unchanged bundle passed the full cooperation/draft-relaunch check when rerun afterward:
  `/private/tmp/crab-coop-handoff-t3fufg7y` (natural exits: 3.83s and 1.19s observed wait).
  The readiness cause is unproven and remains a probe reliability limit; no timeout was loosened.
  This also does not close the separate intermittent CEF shutdown issue.
- Native file/print/authentication/OS-permission/passkey flows remain person-owned. There is no
  generic native-menu automation or browser-wide cancellation guarantee. A site button that invokes
  another native API may still need a person. Existing CLI transport deadlines remain a final bound.
- **Update 2026-11-08:** the agent may put a file the person placed in
  `<support>/agent-uploads` into a file input with `upload:file`; it still cannot answer a native
  chooser or supply a path. The inbox is the person's control, the tool reads only a plain file
  directly in it (no symlinks, no directories, 1 MiB cap), and the page never sees the local path.

## Follow-up — 2026-11-02: one surface contract

The earlier pass made dialogs first-class but left two surfaces with no app-level handler: CEF's
file dialog had no Swift hook in the pinned kit, and the auth challenge was cancelled by CefSwift's
default before the app saw it. Both are now part of one list (`get_surfaces`) so a tab cannot be
visibly waiting while the agent only sees a timeout.

- `EngineNativeSurface` carries kind, owner (`agent`/`person`), origin, bounded detail and
  `is_blocking`. `EngineTab.nativeSurfaces` defaults to `nil` = unsupported; an empty array means
  measured and clear.
- `get_surfaces` returns dialogs and person-owned file/auth/permission surfaces. A blocking surface
  refuses page work with `NativeControlError.surfacePending`, naming the ID and kind.
- `cancel_surface` cancels a file chooser or auth challenge. It never supplies a path or credential,
  and it refuses a dialog (`notCancellable`) so accept/dismiss stays with `handle_dialog`.
- Person-owned surfaces are presented as tab-bound sheets: an `NSOpenPanel`/`NSSavePanel` for a file
  chooser and an `NSAlert` with username/password for HTTP auth. Closing the tab cancels the pending
  callback rather than leaving CEF waiting.
- `scripts/native-surfaces-smoke.sh` proves a page-triggered chooser and a Basic-auth challenge are
  visible, blocking and cancellable over the real socket, without choosing a file or signing in.

Print and passkeys remain person-only; a permission notice is reported as a non-blocking person
surface so an agent can explain why a site is not working, but it is not auto-granted or answered.

The final repository gate passes: **1,772 tests** (810 XCTest + 962 Swift Testing), build, engine
seam, log hygiene, threat inventory and no-ambush checks. Log:
`/private/tmp/crab-native-check-complete.log`. The initial full run exposed a missing frozen test
expectation for `get_dialog`; production capability mapping was present, and the expectation is
now included. Late-arriving dialog diagnostics also have an explicit red/green regression
(`/private/tmp/crab-native-read-race-red.log`, `/private/tmp/crab-native-final-races.log`). The native
sheet test preserves an unfinished prompt across rehosting before accepting it.

The exact final signed bundle passes the complete native fixture, including both select-triggered
and field-triggered alerts: `/private/tmp/crab-native-controls-72rfkjv4`, runner log
`/private/tmp/crab-native-smoke-complete.log`. It also passes the final cooperation/zoom/restore run
without a retry: `/private/tmp/crab-coop-handoff-huke8pw8`, log
`/private/tmp/crab-native-cooperation-complete.log`. Both launches exit naturally (0.42s / 0.26s).
Final bundle/signature log: `/private/tmp/crab-native-bundle-final.log`. The earlier readiness miss
remains recorded above rather than being treated as a proven fix.
