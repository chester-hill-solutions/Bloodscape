# Basic browser functionality — required validation gate

**Requested:** 2026-11-11.\
**Status, reconciled 2026-11-14:** **validation incomplete**. The hash-checked 75-case ledger is 0 Pass / 44 Partial / 31 Not run. [MASTER-PLAN.md](../MASTER-PLAN.md) owns the current baseline, active Rust/Rune/Harbour program and scheduling; this document owns required case definitions and acceptance. Historical BV execution narratives below are evidence context, not competing next-action lists. [AUTH-05](../spike/rune-cef/auth05-gate-exception.json) remains Not run under its explicit approved exception; only that case may be excluded from candidate exit after all other requirements pass. Corrected [persistence timing evidence](../spike/rune-cef/vg16-session-cookie-persistence-retest.json) restored sign-in across two clean relaunches in one fresh profile; broader reliability/isolated-pair/Incognito/crash coverage and intermittent shutdown hang stay open. The layout/divider repaint repair remains a targeted host acceptance item; no composite case is promoted.\
**AUTH-05 exception:** The user approved `AUTH-05-CEF150-CLEAR-DATA-UNSUPPORTED` in [`spike/rune-cef/auth05-gate-exception.json`](../spike/rune-cef/auth05-gate-exception.json). The case remains Not run and is excluded from this candidate gate's exit criteria only; no partial clear action or Pass is claimed. All other 74 cases and exit checks remain required. The pinned CEF limitation is detailed in [`spike/rune-cef/cef150-profile-clear-assessment.md`](../spike/rune-cef/cef150-profile-clear-assessment.md).\
**Applies to:** the macOS Rune/CEF candidate, compared with the current Swift browser.\
**Current sequencing, 2026-11-14:** the user explicitly prioritized Rust, Rune and the redesign now, superseding the earlier gate-before-implementation rule. Develop the isolated replacement now and validate cases with each journey. Complete this checklist, with only recorded exceptions, before production cutover/default changes and release; do not claim the gate has passed.

## What we need before testing

- [ ] **SET-01 — Two identifiable builds.** A reproducible current Swift baseline and isolated Rune candidate, with recorded source revisions, CEF version, toolchains, build configuration and signing mode. Existing unit tests and documentation do not establish that a feature works in Rune.
- [ ] **SET-02 — A usable browser validation shell.** Reachable address bar/navigation, tabs, two windows, two panes, native menus, file/permission surfaces and store adapters. Reuse the existing engine/application behavior where possible. A backend function called directly does not prove the corresponding UI works. Missing required controls are blocking gaps.
- [ ] **SET-03 — Disposable data and accounts.** Separate support/profile/download folders for each build, test files, test origins and controlled sign-in accounts. Never run both builds against the person's real profile or the same writable store. Include fresh, restored, private and intentionally corrupt test states.
- [ ] **SET-04 — A fixture suite.** HTTP navigation/redirect/error routes, forms/editors, cross-origin frames, popups, uploads/downloads, permissions, auth, media, PDF and long/large pages. Use controlled HTTPS where secure contexts are necessary. Reuse existing fixtures before adding new ones.
- [ ] **SET-05 — Evidence and issue tracking.** Every case records build, environment, steps, expected/actual result, evidence and any linked defect. Status is Not run, Partial, Pass, Fail or Blocked. Partial and Blocked do not count as Pass. A feature missing in both builds remains a gap; baseline parity alone is insufficient.

## Required functionality

Every checkbox below is required unless a specific product-scope change is explicitly agreed and recorded. A failed case must be fixed and rerun; it cannot disappear into an overall average score.

### Focus-preserving prompt policy — user preference, 2026-11-11

**Acceptance requirement; partially demonstrated in the disposable prototype, not implemented or validated as browser-wide behavior.**
When a browser-controlled alert or request arrives, surface it quietly without
changing the person's active application, window, tab, pane, keyboard focus,
selection, IME composition or unsent draft. Background pages and agents receive
no special right to interrupt. This is an acceptance requirement within the
browser validation work, not permission to resume broader UI redesign.

* Show a small, persistent, visibly labeled indicator such as **Page needs a
  response**, associated with the requesting tab. Offer **Review** and a discoverable
  list of pending requests; do not open that list, expand a panel, cover the
  current editor or switch to the requesting tab automatically.
* Use a polite accessibility announcement without moving screen-reader focus.
  In-app attention remains available when OS notifications are disabled. Where
  already permitted/enabled, an optional OS notification may surface the pending
  request without activating the browser. No sound, repeated notification spam,
  or raw page message/credential content in the notification by default.
* Opening and answering a request is deliberate. Clicking Review, invoking its
  keyboard command, or explicitly choosing a native action may transfer focus
  into that surface; return focus to the prior valid editor afterward. A person
  clicking Choose File can still open the expected picker directly. Address
  suggestions keep the address field focused; an explicitly opened command
  palette can take focus as requested.
* Coalesce repeated attention signals per tab/origin while preserving distinct
  decisions and callback identities. No auto-accept, auto-deny or silent timeout
  merely to keep the UI quiet. If CEF/OS expires or resets a request, report/remove
  it honestly and never apply a stale response to a replacement document.
* Display the actual origin, request kind and blocking state when reviewed.
  Content supplied by a site cannot make its request appear browser-trusted or
  declare itself urgent enough to bypass this policy.

| Surface | What we can realistically aim for | Constraint to validate |
|---|---|---|
| JavaScript alert/confirm/prompt | Intercept, retain callback, show passive pending state, answer only when requested. | The requesting page's JavaScript may pause until answered. Preserving browser focus does not make the page operation nonblocking. Browser chrome and unrelated tabs must remain usable. |
| Before-unload confirmation | Keep the navigation/close pending and expose Leave/Stay quietly, retaining the page/form. | Never silently discard work or claim that close/navigation completed. Full application quit with pending decisions needs explicit lifecycle handling. |
| HTTP auth and page file chooser | Keep the intercepted request pending; display a browser-owned request indicator; present credential/file UI on deliberate action. | Credentials/files remain person-owned, callbacks resolve once, and native UI takes focus when the person opens it. |
| Site permission request | Surface a quiet site/origin-scoped decision. | The current adapter dismisses an undecided synchronous request and applies a saved decision on site retry. Do not promise the original request will resume without adding and testing async support. |
| OS permission, passkey, keychain and other system-owned dialogs | Delay initiating them until the person explicitly requests the relevant operation, where the platform allows. | The OS controls presentation/focus once invoked; some dialogs cannot be restyled, deferred or made non-activating by the browser. Record each actual exception. |
| Page-authored HTML overlays | Keep browser-owned notifications separate and truthful. | A site's own DOM modal/focus behavior is not generally under browser-chrome control. Do not rewrite arbitrary sites to imply this guarantee. |

Current source evidence: [page dialog session](../Sources/CefEngine/CefPageDialogSession.swift)
already stores pending callbacks but automatically opens a sheet when attached to
a visible window; [CEF delegate integration](../Sources/CefEngine/CefEngineTab.swift)
intercepts JS/file/auth surfaces and documents the permission retry limitation.
Those mechanisms support this direction but do not establish focus preservation.

Apply this policy when running VIEW-05, INPUT-04, FORM-02/03, SEC-01, LIFE-04 and
AX-02/03. Trigger requests from both the active page and a background page while
the person is typing/composing in another page or browser field. Assert that
focus, selection and subsequent keystrokes remain with that editor; the pending
request is visible and keyboard-accessible; notifications do not activate the
app; deliberate Review works; and stale/repeated requests cannot steal focus.
Once the person opens a genuinely modal/native decision, verify that the mixed
AX bridge respects its modality and does not expose blocked content behind it.

### 1. Launch, windows and application lifetime

- [ ] **LIFE-01 — Launch and relaunch:** fresh launch, warm launch, opening an already-running app, and reopening from Finder/Dock; no duplicate app/service instances or blank windows.
- [ ] **LIFE-02 — Window controls:** create a second window, switch between windows, minimize/restore, resize, hide/show, enter/exit fullscreen, and open/close a Little Window. Commands target the intended window.
- [ ] **LIFE-03 — All close/quit routes:** close tab versus close window, last-window close, Cmd-Q, application menu Quit, Dock Quit and the validation shell's close action. CEF finishes closing before native hosts are destroyed; no lingering test helpers or shells.
- [ ] **LIFE-04 — Pending work at shutdown:** quit with a loading page, pending native dialog, download and unsaved form/before-unload prompt. Cancelled quit leaves the app usable; completed quit does not hang or silently bypass the expected decision.

### 2. Address bar and navigation

- [ ] **NAV-01 — Address entry:** typed/pasted URLs, search terms, Unicode, long addresses, query strings and fragments; no corruption or incorrect search/navigation choice. The committed address always describes the displayed page.
- [ ] **NAV-02 — Address editing:** Cmd-L selects the address, typing replaces it, suggestions accept mouse/arrows/Enter, Escape reverts appropriately, and background navigation never overwrites an active draft.
- [ ] **NAV-03 — Navigation controls:** back, forward, reload, reload ignoring cache and stop-loading work, with truthful enabled/loading states. Restore expected scroll position and form state when navigating history.
- [ ] **NAV-04 — Real navigation patterns:** HTTP redirects, HTTPS redirects, same-document fragments, SPA pushState/replaceState routes, back/forward through SPA history and navigation while another load is pending.
- [ ] **NAV-05 — Links and destinations:** normal click, modifier/middle click, open in new/background tab/window, target=_blank, window.open, blocked popups and external schemes. Personal local-file handling follows existing policy; agent file restrictions remain separate.
- [ ] **NAV-06 — Failure recovery:** malformed/unreachable URLs, DNS failure, offline state, slow/hung load, server errors and TLS failures; useful recovery without misleading success or loss of the prior address/draft.

### 3. Tabs, spaces and multiple windows

- [ ] **TAB-01 — Tab lifecycle:** create, select, close, reopen/restore, pin/unpin, mute/unmute and close multiple tabs. Active-tab fallback is predictable, with no unintended tab/window closure.
- [ ] **TAB-02 — Organization:** reorder tabs/folders, move between supported spaces/windows, favorites and pinned ordering, long titles and enough tabs to require scrolling; keyboard alternatives work.
- [ ] **TAB-03 — Background tabs:** background navigation/loading/title/favicon changes do not steal focus, change the foreground address or display another tab's content. Return to a tab without losing its live page state.
- [ ] **TAB-04 — Space/window ownership:** switching spaces restores the correct tabs, panes and profile; two windows stay consistent while commands, history and store updates route to the correct owner.

### 4. Page hosting, splits and display geometry

- [ ] **VIEW-01 — Native page lifetime:** repeated tab/space switches, hiding/showing panels and moving panes preserve browser identity, document state and renderer lifetime; no accidental page recreation.
- [ ] **VIEW-02 — Split workspace:** two real pages side by side and stacked, activate either page, resize dividers, reorder/swap/rotate, focus one pane, restore layout and close a split without affecting the wrong tab.
- [ ] **VIEW-03 — Resize and scaling:** small/normal/large windows, minimum dimensions, Retina/non-Retina displays and moving between displays; pixels, hit targets, text caret, menus and screenshots stay aligned.
- [ ] **VIEW-04 — Scroll and zoom:** wheel/trackpad scrolling, momentum, horizontal scrolling, page zoom/reset, fixed viewport widths and oversized pages. Pane scrolling and page scrolling do not fight each other.
- [ ] **VIEW-05 — Overlapping chrome:** address suggestions, find bar, command palette, drawers, tooltips, context menus and modal sheets appear above the page correctly. Nothing clicks through a blocking surface; dismissal restores valid focus.

### 5. Keyboard, pointer and text editing

- [ ] **INPUT-01 — Native pointer behavior:** click, double/triple click, selection drag, hover, right/control click, middle click and supported trackpad gestures; hit testing remains accurate after scrolling/zoom/resizing.
- [ ] **INPUT-02 — Full text editing:** plain input, textarea, contenteditable/rich editor, password field, caret movement, selection, delete, undo/redo, multiline editing and long pasted content.
- [ ] **INPUT-03 — Browser/page shortcut ownership:** Cmd-L/T/W/F, find next/previous, tab switching, reload, zoom, copy/paste and website shortcuts. Each key is handled once by the correct target; browser commands do not also type into the page.
- [ ] **INPUT-04 — Focus transitions:** chrome → page → another page → native popup/dialog → chrome, including window reactivation. Tab/Shift-Tab order, first click after activation, Escape and Return remain correct.
- [ ] **INPUT-05 — International input:** Japanese/Chinese IME composition, dead keys/accents, emoji, non-US keyboard layouts and RTL text. Composition candidates follow the caret; Enter/Escape do not also navigate, submit or close an unrelated surface.
- [ ] **INPUT-06 — Trusted input:** representative websites receive real trusted click/key/input events with no duplicate events or characters, stale-target delivery, or synthetic DOM substitution.

### 6. Clipboard, drag and drop

- [ ] **DATA-01 — Clipboard:** copy/cut/paste/select all in chrome and web editors; plain/rich text, Unicode, URLs and images where supported. OS Edit menu actions address the actual editor.
- [ ] **DATA-02 — Selection and link actions:** copy selected page text, copy link/address and open links from contextual menus; no unexpected navigation or focus loss.
- [ ] **DATA-03 — Drag/drop:** files from Finder to a web upload target, links/text into appropriate fields, internal tab/pane dragging and cancellation. Cross-window gestures and native page drags do not get mistaken for browser rearrangement.

### 7. Forms, dialogs and native controls

- [ ] **FORM-01 — Form controls:** text/password/email/number/date fields, textarea, checkbox, radio, single/multi-select, disabled/read-only inputs, validation and submit/reset.
- [ ] **FORM-02 — Native pickers:** select menus, file chooser and supported date/color pickers open in the right window, accept/cancel correctly, retain focus and remain usable during CEF message pumping.
- [ ] **FORM-03 — Page dialogs:** alert, confirm, prompt and before-unload; correct origin, accept/cancel/result and no deadlock when navigating or closing their tab/window. Arriving requests follow the focus-preserving prompt policy; the affected page's paused/waiting state is truthful.
- [ ] **FORM-04 — Complex editing:** a controlled rich-text editor and spreadsheet/grid exercise keyboard navigation, clipboard, drag/selection, nested scrolling and focus inside cross-origin frames.

### 8. Website and media compatibility

- [ ] **WEB-01 — Rendering:** HTML/CSS/JavaScript, responsive layouts, web fonts, Unicode, canvas and WebGL on representative fixtures; no blank/black/stale regions when the window is occluded or restored.
- [ ] **WEB-02 — Modern web behavior:** fetch/XHR, WebSockets, workers, service workers/cache, navigation intercepts and cross-origin iframes. A real interactive app continues working after tab/window switches.
- [ ] **WEB-03 — Media:** common non-DRM audio/video fixtures, play/pause/seek, tab mute, inline/fullscreen transitions and background/closed-tab behavior. Supported codec claims come from playback tests.
- [ ] **WEB-04 — PDF reading:** open a local/downloaded and HTTPS PDF, scroll, zoom, follow links and download/save it without a broken viewer or accidental external-app fallback.

### 9. Profiles, sign-in and site storage

- [ ] **AUTH-01 — Routine sign-in:** controlled password login, logout, session expiry, redirects, HTTP auth and a third-party/OAuth-style popup flow. Cancel/retry does not strand a tab or leak credentials into logs.
- [ ] **AUTH-02 — Platform authentication:** password-manager/autofill integration and passkey/WebAuthn/2FA paths exposed by the current product; verify OS dialogs, cancellation and return to the right page using test accounts/devices.
- [ ] **AUTH-03 — Persistence:** cookies, localStorage, IndexedDB and remembered sessions survive or expire according to settings; changing the persistent-session setting has the stated effect after relaunch.
- [ ] **AUTH-04 — Isolation:** personal, agent, private and additional profiles cannot see each other's site storage. Private data stays out of durable workspace/history/session files, including after crashes.
- [ ] **AUTH-05 — Clearing data:** clear the applicable history/cookies/site data and verify the selected scope, subsequent logout/reload and unaffected other profiles. No hidden cross-profile clearing or retention.

### 10. Downloads, uploads, printing and saving

- [ ] **FILE-01 — Downloads:** download a known file; correct bytes/hash, name, destination, size and completion status. Test redirects, duplicate filenames, non-ASCII names, unknown sizes and large files.
- [ ] **FILE-02 — Download failure/lifecycle:** cancellation, interrupted connection, unavailable destination, disk-full/write failure and app quit. Retry/resume behavior is honest; incomplete files never appear complete.
- [ ] **FILE-03 — Uploads:** choose/cancel, single/multiple files, file-type restrictions and page receipt of the correct filename/bytes. Choosers target the right tab/profile and cannot expose another session's files.
- [ ] **FILE-04 — OS file actions:** reveal/open downloaded files and save destinations; no incorrect file launched or silent overwrite.
- [ ] **FILE-05 — Print and save:** open/cancel native print, save a page as PDF through the current Save Page As command, and verify the resulting PDF's content and page layout. A command returning without output is not a pass.

### 11. Permissions and browser security behavior

- [ ] **SEC-01 — Site permissions:** camera, microphone, location and any other offered permissions show truthful origin/profile; allow/deny, OS denial, revocation and requesting again work. Private mode does not retain grants improperly.
- [ ] **SEC-02 — Credentials and secure transport:** correct site identity/connection treatment, certificate-error refusal, no silent insecure downgrade or automatic bypass. Test invalid certificates using controlled fixtures; do not bypass warnings to make a case pass.
- [ ] **SEC-03 — Boundaries:** scheme restrictions, popup/external-app confirmation behavior, local-file rules and person-owned native prompts retain their current meaning. Page content never impersonates trusted browser chrome.
- [ ] **SEC-04 — Privacy controls:** current ad/tracker-blocking toggle and exceptions behave as documented, with truthful coverage; diagnostic/protocol/status logs do not gain page content, passwords or tokens.

### 12. Browser library, settings and recovery

- [ ] **STORE-01 — History and bookmarks:** record/search/open/delete in the right profile, create/edit/remove bookmarks and preserve ordering, duplicates/Unicode and multiwindow consistency.
- [ ] **STORE-02 — Archive and undo:** close/archive/reopen and undo/redo supported browser operations without losing tabs, crossing profile boundaries or restoring the wrong page.
- [ ] **STORE-03 — Settings:** search engine, start/new-tab page, restore-session, downloads, privacy and profile settings apply/persist as promised; invalid edits and save failures preserve the person's work.
- [ ] **STORE-04 — Session restore:** restart with multiple windows/spaces/tabs/panes, remembered settings and a completed download/history/bookmark change; preserve supported state and do not restore private sessions.
- [ ] **STORE-05 — File compatibility/recovery:** existing supported workspace schemas, corrupt/partially written/newer-version files and failed writes produce safe recovery/refusal. One writer per store; rollback does not discard newly created work.
- [ ] **STORE-06 — Browser import:** import representative bookmarks/history supported today, including partial failure/cancel/duplicates, without corrupting the existing store.

### 13. Find, commands and native integration

- [ ] **MAC-01 — Find in page:** open, type, next/previous, wrap, no-match, dismiss and refocus, including after navigation/tab change. Do not invent a result count unavailable from the backend.
- [ ] **MAC-02 — Command consistency:** every currently advertised command is mapped to a live validation case. Menu, toolbar, palette and shortcut agree on behavior, enablement, selected state and window target; no enabled no-ops.
- [ ] **MAC-03 — macOS handoff:** open a URL from another app and supported AppleScript commands, Dock reopen, standard Edit/Window menu behavior and OS-owned dialog parenting.
- [ ] **MAC-04 — Packaged execution:** normal signed bundle launch, CEF helpers/resources, credential access and platform permission descriptions. Ad-hoc probe success alone does not prove the signed app works.
- [ ] **MAC-05 — Existing auxiliary surfaces:** terminal open/edit/resize/close and shell cleanup, diagnostics export and update-panel behavior stay functional where present. These do not need redesign to pass.

### 14. Accessibility and readable UI

- [ ] **AX-01 — Combined native tree:** Rune chrome and CEF page are both exposed, with correct roles/names/values/actions and no duplicated, hidden or stale subtrees. **Single-page prototype omission fixed and regression-tested; broader browser/layout coverage still required.**
- [ ] **AX-02 — Real screen reader use:** VoiceOver reads and operates chrome, page content, form controls, menus and dialogs; traversal crosses the native boundary in both directions.
- [ ] **AX-03 — Keyboard-only browsing:** navigate/search, switch/close tabs, find text, edit/submit a form, upload/download and dismiss a modal without a pointer. Focus is visible and never trapped unintentionally.
- [ ] **AX-04 — Accessible presentation:** light/dark/high-contrast settings, reduced motion and 200% UI text scaling; labels/actions remain readable/reachable and status is not color-only. UI scaling is independent from page zoom.

### 15. Reliability and responsiveness

- [ ] **REL-01 — Sustained use:** a documented mixed browsing run with many tabs, two windows, splits, media, forms and repeated tab/space switching. No progressive input failure, unbounded memory growth or disappearing pages.
- [ ] **REL-02 — Failure isolation:** renderer crash/hang, GPU-process restart and agent-service loss leave recoverable browser UI. No frozen native modal or blocked main thread; losing the agent does not break personal browsing.
- [ ] **REL-03 — Interruption:** sleep/wake, background/occlusion, network disconnect/reconnect and display attach/detach preserve valid pages and restore usable input/rendering.
- [ ] **REL-04 — Measured performance:** compare cold/warm startup, tab switch, scrolling/resize, input latency, idle CPU/wakeups and app+helper memory with the same Swift fixtures. No permanent busy redraw/poll loop introduced by Rune. Record CEF's existing 30 Hz fallback separately.
  Measurement protocol: [ARD-03a](../MASTER-PLAN.md#acceptance-carried-into-the-migration) applies Ardia's interleaved local-fixture methodology to this existing gate; it records engine/signing/occlusion differences and establishes repeatability before thresholds. This is validation support, not a new completed acceptance claim.
- [ ] **REL-05 — Repeated clean lifecycle:** at least 20 launch/browse/close cycles, including every quit route, with process/resource checks. No helper/PTY leaks or failure that appears only after relaunch.

## How we will prove it

1. **Baseline first:** run the required journeys in a reproducible Swift build to establish current behavior and expose pre-existing defects. The production bundle was removed during the earlier disk cleanup, so rebuild a disposable baseline before comparing it.
2. **Deterministic fixtures:** use real HTTP/HTTPS responses and real CEF input, native controls and file bytes. Add fixture coverage for missing cases, rather than depend on changing public websites.
3. **Live native UI:** exercise mouse, keyboard, IME, accessibility, modal loops, windows and packaged helper lifetime. Rune headless screenshots and model tests support this; they cannot substitute for it.
4. **Representative real browsing:** repeat the main journeys on an ordinary content site and controlled account flows/editors/media services. Record exact site/version/date and distinguish a site's intentional Chromium/CEF restriction from an integration defect. Neither is a silent pass.
5. **Repeat and record:** attach evidence and rerun after fixes. Existing tests/smokes remain required and are reused where relevant; passing an agent-transport smoke is not evidence that the visible UI control works.

Suggested environment matrix: fresh/restored/private profiles; 900×650, 1280×800, 1600×1000 and Little Window; light/dark; normal and 200% UI text; 1×/2× displays; one/two windows and panes; online/offline. Run a representative cross-product of high-risk cases, not every possible combination. Cases involving two displays or special input hardware remain Blocked until that environment is available.

Reuse anchors: [command catalog](../Sources/BaseKit/CommandCatalog.swift), [engine tab interface](../Sources/EngineBridge/EngineTab.swift), [existing form fixture](../scripts/fixtures/form.html), [browser fixture](../scripts/fixtures/browser-gate.html), [download smoke](../scripts/download-smoke.sh), [native-surface smoke](../scripts/native-surfaces-smoke.sh), [normal checks](../scripts/check.sh), and the [live Rune probe](../spike/rune-cef/README.md). New harness code should adapt those seams, without porting the application state or redesigning product screens.

## Current evidence and next work

The Rune spike now covers retained two-pane tabs in two native windows (bounded BV-38 acceptance). Bounded live evidence includes trusted input/clicks, native select and scrolling, two-pane resize/hide/show/close, mixed AX discovery/hit testing, five deliberate JS-dialog answer paths, ordinary window close, Finish and Cmd-Q. These observations support parts of the cases above; **none marks an entire browser category complete**. Website sign-in, files, full window workflows and actual VoiceOver have not passed.

The mixed accessibility omission has since been fixed in that prototype. A
matched-build disabled/enabled comparison verifies both trees, unique nodes,
native actions and values, focus transitions, parent relationships, point hit
testing and clean detach. See the [bridge results](../spike/rune-cef/README.md#accessibility-bridge--diagnosis-and-verified-fix).
Full AX-01 and actual VoiceOver acceptance remain open for the browser candidate.

### Bounded prototype batch — complete, with limitations

The bounded deliverable is a one/two-page validation browser with real window
behavior, a mixed native accessibility bridge and focus-preserving JavaScript
request handling. It establishes prototype behavior before expanding to the
remaining everyday browser workflows.

The worker handled bounded prototype/evidence tasks; the parent owned contracts,
review and all live desktop acceptance. Only the parent operated the live desktop.

| ID | Deliverable and owned scope | Dependencies | Observable acceptance |
|---|---|---|---|
| BV-01 | Worker: rebuild the Swift baseline using existing scripts, with a uniquely named bundle and disposable support directory; record source/build provenance and per-case evidence. Writes limited to generated baseline artifacts and evidence, with no product-source repair bundled into this task. | — | Baseline launches, navigates and exits through a normal quit path; record failures rather than silently changing scope. Covers the start of SET-01/03/05. |
| BV-02 | Worker: normal window close/Cmd-Q and actual resizing in `spike/rune-cef/src/main.rs` and `cef-host/Sources/CrabRuneCEF/Host.swift`; add focused regression assertions in the existing verifier. | BV-01; parent locks close/quit ordering | Normal close/quit wait for CEF completion and leave no test helpers. Resizing visibly changes viewport geometry while preserving browser identity and field value. Covers parts of LIFE-02/03 and VIEW-01/03. |
| BV-03 | Worker: extend `NativeAXBridge.m` and its header from one native host to an ordered weak-host registry per root; retain the existing Rune forwarding methods and original content view. | Parent reviews the registry/lifetime contract; after BV-02 | Two registered native subtrees remain distinct; focus/hit tests route correctly; hiding/detaching one removes only that subtree; final detach restores/inerts the wrapper safely. Existing single-page off/on regression still passes. |
| BV-04 | Worker: two stable CEF page slots and fixtures in `Host.swift`, `src/main.rs` and `fixture.html`; extend native audits and verification. Reuse the existing CEF backend. | BV-02/03 | Both pages render and accept independent input; resize/switch focus without recreation; both appear once in AX; closing one leaves the other's document/value intact. Covers parts of VIEW-01/02 and AX-01. |
| BV-05 | Worker: minimal pending-request indicator and deliberate Review/answer controls in the prototype, using intercepted CEF JS-dialog callbacks and tab/document identity. Reuse existing dialog value shapes; no new public protocol or presentation system. | BV-04; parent locks callback/reset/close behavior | Trigger alert/confirm/prompt while typing in the other pane: focus/selection/composition stay put, subsequent keys reach the original editor, the request is discoverable, and only an explicit response resumes it. Reset/close cannot resolve the wrong document. Covers FORM-03 and INPUT-04. |
| BV-06 | Parent: independent review of the worker changes, live accessibility/focus/lifecycle acceptance, then worker updates evidence from verified results. | BV-02–05 | **Complete for this bounded batch.** The single-pane bridge regression and new two-pane cases pass; review findings were resolved and rechecked. Remaining cases retain accurate limitations. |

Execution record (2026-11-11):

* **BV-01 bounded pass:** fresh Swift build, unique bundle identity, disposable support, mock keychain; parent observed local-page navigation/rendering and Cmd-Q with no remaining helpers. Page content was absent from baseline OS AX and coordinate Act clicks did not update the result; no baseline interaction/AX pass is implied. Provenance: `spike/rune-cef/baseline-results.json`.
* **BV-02 implementation and live pass:** ordinary titled/resizable window close and Cmd-Q exit with no helpers; synchronous Rune quit audit reports CEF uninitialized and zero owned browsers. Native viewport bounds change with browser identity stable. Evidence: `bv02-window-close.json`, `bv02-native-quit.json`.
* **BV-03 implementation reviewed/built:** ordered weak-host registry preserves Rune forwarding/content view; per-host hit tests, occurrence counts, visibility filtering and independent removal implemented.
* **BV-04 bounded live pass:** two stable browser IDs, independent trusted input/click, native titlebar zoom resize with values retained, two hide/show cycles, independent left close/right input and Finish/no-helper cleanup passed. Initial show lost Chromium AX children; layout notifications alone failed. Reasserting CEF accessibility on show restored its subtree without recreating browser/document or moving the peer's focus. Evidence: `spike/rune-cef/bv04-two-pane.json`; earlier partial/failure records retained as diagnosis evidence.
* **BV-05/BV-06 bounded live pass:** all five answer paths (alert OK; confirm OK/Cancel; prompt supplied text/Cancel) preserve the peer's selection and subsequent trusted typing. Deliberate Review and observed editor return passed. Closing a pending page leaves its peer usable. Explicit Reload deliberately cancels old-page requests before reloading the same browser; no request is answered on arrival. Deferred focus return passed in live CUA. The enabled two-pane dialog/reset/resize/hide/close/Finish verifier passed: `spike/rune-cef/bv05-two-pane-dialogs.json`. Single-pane bridge-off omission reproduced and bridge-on regression passed: `bv06-single-pane-control.json`, `bv06-single-pane-enabled.json`. Two-pane Cmd-Q audit passed with zero initialized CEF runtime and zero owned browsers: `bv06-native-quit.json`.

Source, Rust executable and native library hashes match between the current single-pane bridge-off and bridge-on evidence; bundle hashes differ because their launch configuration differs. The baseline build and bounded launch evidence is `spike/rune-cef/baseline-results.json`; baseline page controls were absent from OS AX and coordinate clicks did not update the page, so no interaction parity is claimed.

**Modal/visibility result:** the strict CEF 150 rerun showed that logical conceal/show restores the requesting pane's real AX subtree while its JavaScript alert remains pending; the peer's selection remained intact. Earlier NSView-hide experiments that lost the paused page's AX cache remain historical diagnostics, not the final candidate result.

Locked product scope: browser application/state ownership, storage formats,
public agent behavior, and the shared production dependency pins remain unchanged.
The explicitly authorized CEF 150 validation ran in a disposable isolated clone;
it did not update the shared production Vendor/CefSwift copy. Native host identities remain
stable. The AX registry preserves each engine's own nodes rather than copying a
DOM into Rune. Pending JS callbacks are never accepted or dismissed on arrival.
Explicit Reload is a deliberate abandonment action: it cancels callbacks for the
old page before reloading. Close/reset discards the old page's pending callbacks;
neither action answers a replacement document's request.

Deferred: broader composition/IME cases, actual VoiceOver, OS notifications/background
activation, broader file/auth/OS-permission coverage, general overlay composition,
full tab/window management and the rest of the 75-case matrix. Those remain open
gates. The batch establishes prototype feasibility only; no production migration
or visual redesign is authorized by these results.

Built-in password-vault development, extensions, account sync, DRM service certification, new agent capabilities, new platforms and visual redesign are separate programs. Existing advertised functionality in those areas still requires regression coverage; this exclusion cannot be used to remove a current user workflow silently.

### Next execution batch — bounded tabs complete; multiple windows next

User authorization: “Do the needful browser work.” Continue validation and repairs;
hosted notification deployment is outside this batch. Preserve the isolated
prototype/profile, pinned Rune revision and shared production CEF 148 dependency.
CEF 150 is authorized only inside its disposable evaluation clone.

| ID | Ownership and deliverable | Acceptance |
|---|---|---|
| BV-07 | Parent: reproduce and repair paused-alert hide/show AX loss. Worker: strengthen the existing verifier against the exact pending-request sequence. | Hidden pane excluded from AX/input; showing it restores its own real Chromium subtree while the same alert is still pending, without answering it, recreating the page or disturbing peer edits. Deliberate review and normal hide/show continue working. |
| BV-08 | Worker: Rune navigation controls. Parent: native active-pane commands/snapshot and integration. | Address entry, pane targeting, history, reload/stop and truthful URL/loading/error state work through the actual UI with stable native browser IDs. Address drafts survive unrelated updates. |
| BV-09 | Parent: native acceptance for the new shell and accessibility/input paths; workers update evidence from observed results. | Record actual VoiceOver/IME/background activation coverage separately from AX inspection; retain open gates when environment or controls prevent a real test. |
| BV-10 | Parent: cancelable before-unload close/quit integration in the isolated prototype. Worker: early native close interception and its direct-selector regression probe. | Native close is intercepted before Rune hides the window; CEF closes without force; Stay retains the affected browser and draft, Leave closes it; cancellation clears the prototype's quit intent. Require live native acceptance before passing LIFE-04. |
| BV-11 | Parent: native file chooser and cross-origin frame acceptance. `browser_validation_worker` (Luna): bounded multipart fixture and regression tests. | Observe the real chooser, select/cancel, and—when explicitly authorized—submit generated single/multiple files with matching filenames, byte counts and hashes. Verify actual keyboard input in the exposed cross-origin frame. Keep broader FILE-03 cases open. |
| BV-12 | `auth_surface` (Luna): quiet authentication queue, deliberate review and single-use completion. Parent: integration review and live authentication/lifecycle acceptance. | Challenge arrival preserves peer editing and focus; Review alone opens the secure credential sheet. Test cancel, synthetic sign-in and invalidation during navigation/close. No credentials in logs or persistence. Keep broader AUTH and OS-notification gates open. |
| BV-13 | Bounded isolated CEF 150 evaluation complete; no shared dependency migration performed. | The file-picker cancellation fix passed the real single/multiple picker checks, and the candidate passed bounded navigation, paused-alert AX, authentication and close verification. Broader FILE/AUTH/AX cases remain open; no speculative feature flag or production dependency-pin change was made. |


Current continuation: bounded retained tabs and two native windows pass in BV-38.
BV-16 location and BV-17 top-level media have bounded implementation and live
acceptance below; full permission and browser validation remains incomplete.
The existing one-window CEF 150 build is preserved in `.cache/bv22-source-snapshot`
before refreshing its disposable workspace. Canonical prototype sources are edited
and copied into that workspace before compiling; production sources and pins stay
outside this batch.

| ID | Owner / model | Depends on | Deliverable and acceptance |
|---|---|---|---|
| BV-14 | `auth_surface`: native ownership/tests; `browser_validation_worker`: Rune controls. Parent: contracts, review and live acceptance. | BV-13 | **Bounded prototype pass.** Opt-in tabs retain two real panes; visible and keyboard create/select/close preserve browser IDs and drafts. Only selected-tab hosts appear in AX/input. Background requests stay passive while peer editing continues; Review resolves the correct browser. Scoped Stay/Leave and queued all-tab quit pass; legacy two-pane mode remains usable. Full TAB-01/02/04 remain open for reopen, pin/mute, organization, persistence and window/space movement. See `spike/rune-cef/bv28-tabs-validation.json`. |
| BV-15 | Parent owns window contract after BV-14; bounded worker assignments follow that contract. | BV-14 | Separate per-window ownership and close from process quit, then create/switch/close two native Rune windows and verify commands, AX and requests route to the intended owner. Bounded two-window ownership, quiet background requests, independent navigation/tabs, local/global closing and legacy regressions pass (BV-38). The reproduced window-Stay tab-control defect is repaired; full window/lifecycle matrices remain open. |

Backout is limited to prototype sources and the disposable CEF 150 workspace.
Do not change CEF/Rune revisions, real profiles, hosted notifications or production
store adapters. Escalate only a concrete unresolved lifetime/close boundary;
return bounded edits to Luna after deciding it. A tab-only pass cannot close the
multiple-window gate.


### BV-15 execution contract — multiple native windows

Authorized by the next “Go”. Keep CEF 150 in the disposable clone and preserve
BV-28 in `.cache/bv28-source-snapshot`; obsolete canonical build caches were
removed to recover build space. Production files, profiles and pins are outside
this work.

* Native owner: `auth_surface` (existing Luna) changes `Host.swift` and a small
  window-lifetime model/tests. One Probe retains each window's existing tabs,
  slots, callbacks, close sequence and AX root. An application coordinator owns
  the CEF runtime and serial global quit; a drained window never shuts CEF down
  while another owner or reserved window remains alive.
* Rune owner: `browser_validation_worker` (existing Luna) changes `main.rs` and
  `run.sh`. `CRAB_RUNE_WINDOWS=1` enables dynamic New/Close window and explicit
  window selectors, each with visible pending-response text. `open_window`
  creates another ordinary main window, with stable owner ID supplied using
  `App::init`. Default multi-window apps close with `Tx::close_window` after
  native drain; `Tx::quit` remains process-wide. No borrowed NSView is retained.
* Parent owns the ABI, integration, independent review and live acceptance.
  The existing Rune worker also owns the bounded verifier/provenance edits after
  its shell handoff. Native/Rust edits are independent under this contract;
  builds and source refreshes are parent-only and sequential.

ABI: every existing window-local `crab_cef_*` call takes `owner_id: Int32` first,
including attach, navigation/tabs, focus, pending/review, close and local lifecycle.
Attach is `(owner_id, root)`. Local lifecycle is 0 running, 1 closing, 2 drained.
Global functions retain no owner argument: start/application bootstrap/quit audit,
plus `reserve_window() -> Int32`, `request_quit()`, `global_lifecycle_state()`,
`windows_state(buffer,capacity)` and `focus_window(owner_id) -> Int32`.
Reserve returns 0 when unavailable; owner 1 is reserved at startup. Global lifecycle
is 0 running, 1 quit pending, 2 CEF shut down. The window-state JSON is
`{enabled,quitting,can_create,windows:[{id,title,available,closing,pending_count,key}]}`.
Pending creation reservations participate in global shutdown. Up to four live
windows is a prototype limit, not a full window-management pass.

Native window Close and Shift-Command-W close only that owner. Command-W closes
its active tab when tabs are enabled, otherwise its window. Command-Q, menu Quit
and Finish close the entire process sequentially. Stay cancels global quit;
already accepted/closed owners do not reopen. Other explicit window-close requests
may queue behind the current window decision and must survive a canceled quit.
No close force-accepts a request. Tab/window creation is blocked during quit.

A background-window request captures the actual key window/responder, retains its
own requesting owner/browser identity, and changes neither key window nor active
tab. Review uses the requesting window deliberately; focus return never activates
another window or focuses a concealed/dead host. Add owner_id to JSON evidence;
log OWNER_ATTACHED, OWNER_CLOSE_REQUESTED, OWNER_DRAINED, GLOBAL_QUIT_REQUESTED
and GLOBAL_QUIT_CANCELLED. Global SHUTDOWN_COMPLETE remains one final marker.

Acceptance: two native windows with independent navigation, tabs and drafts;
commands target the specified owner even during background polling; each mixed
AX tree contains only its own native hosts. Background alerts stay quiet while
the foreground editor keeps selection/typing; deliberate Review answers the
correct owner. Close/Stay preserves the right window; close/Leave drains just it
and leaves the peer usable. Global Quit waits for every window, cancels on Stay,
and finishes with zero browsers/helpers. New-window/quit ordering and legacy
one-window behavior receive focused regressions. Broader LIFE/TAB/75-case gates
remain open until their complete matrices have current evidence.

BV-29 historical implementation status (2026-11-11): canonical sources now have explicit
window ownership, dynamic Rune windows, per-window tabs and commands, quiet
cross-window request evidence, and ordered global quit. Independent review repaired
the Boolean window-focus JSON contract, switching to a closing window for Review,
partial-attach cleanup, and final-owner shutdown. Six tests pass against
byte-identical copies of the pure lifetime model and its tests in a temporary,
dependency-free Swift package; this does **not** compile the CEF host. The native sources type-check against the preserved CEF 150 modules, and the
Rust shell type-checks as metadata against the preserved Rune dependencies.
Host syntax parsing and runner shell syntax also pass. Neither check links a new
app or replaces the integrated build/native-test gate. Full CEF/Swift/Rust integration and all
live multi-window acceptance remain unverified. The Mac fell below 1 GB free;
obsolete generated caches were removed, and the user was asked to free at least
5 GB. The existing isolated BV-28 candidate, its source snapshot and evidence have
not been refreshed or overwritten. Resume with source refresh, full build/native
tests, then the two-window and legacy UI sequences above. Five synthetic provenance tests pass, and the live verifier is prepared but has
not been exercised against a new window session. Evidence:
`spike/rune-cef/bv29-window-implementation.json`. No migration gate closes
from these isolated checks.

BV-30 pre-push update: disk capacity recovered. The isolated CEF 150 workspace
was refreshed and the multi-window/tab candidate built and packaged successfully.
All 23 integrated native tests (8 XCTest + 15 Swift Testing), five provenance
tests and seven fixture-server tests pass. Build artifacts still match their
recorded source and binary hashes after testing. See
`spike/rune-cef/bv30-window-build.json`. BV-29 remains a historical record of the
earlier disk blocker; BV-28 is preserved in its source/binary snapshot, while the
active isolated app is now the untested-live BV-30 candidate. No live acceptance
or migration gate is passed by a build.

BV-15 live sequence reference (executed for the bounded BV-38 result; retain for regression):

1. Common prelude for both verifier modes: create Window 2, including Command-N
   from native page focus; enter trusted drafts `window-one-left-kept`,
   `window-one-right-kept`, `window-two-left-kept`, `window-two-right-kept`.
   Click a real page button in each owner. Schedule Window 1's alert, focus Window 2,
   select nonempty peer text before receipt, then type `window-two-after-alert`
   before deliberately focusing Window 1 and choosing Review. Verify both native
   AX roots and that pending attention never changes the foreground owner.
2. `verify-windows.py --lifecycle windows`: exercise Window 2's own tab creation
   and scoped close; independently navigate Window 1/2 to `/page/a` and `/page/b`.
   Close Window 1, type `window-two-after-peer-close` in Window 2, then close the
   last window. Confirm one CEF shutdown, zero-browser quit audit, and no helpers.
3. `verify-windows.py --lifecycle quit`: after the common prelude, arm beforeunload
   in both owners. Exercise local Stay, global Stay, retry, first-owner Leave then
   second-owner Stay, and final retry/Leave. Verify serialized owner decisions,
   no reopening of already accepted owners, and explicit queued local Close
   surviving cancellation of global quit. Use Shift-Command-W/native close too.
4. Focused legacy checks with windows off, tabs on and off; save provenance/logs
   before changing package flags. Restore the multi-window/tab candidate at the
   end. Full native tests now pass for BV-30; execute the remaining live sequences
   without changing source during a session.

BV-38 current outcome: bounded two-window acceptance and focused legacy regressions
pass on final source `717e195323ee5782149dbafdcb8931009e1ae7bf8cf9d635b9b1f60764573ff5`.
Two owners retain independent drafts, tabs and navigation. A background alert
surfaces Needs response without changing the foreground key window, editor,
selected range or trusted typing. Each real mixed AX tree exposes its own two
native hosts; deliberate Review alone presents the requesting owner's sheet.
Native local Close preserves the peer; global Quit serializes owners, cancels on
Stay, preserves explicitly queued local Close, and does not reopen accepted owners.

Live testing reproduced a defect twice: local window-close Stay left tabs marked
closing, disabling Close tab. The one-line cleanup fix is covered by actual
window/tab/global Stay flows, five clean native tabs-state snapshots, and negative
controls rejecting missing snapshots or stale closing flags. New tab and another
tab-close request work after Stay. All 23 native tests pass. The two final window
runs (BV-34/BV-35) and both legacy configurations (BV-36/BV-37) share the final
compiled source; package signatures differ by feature flags. The exact tested
multi-window/tab manifest was restored. The fixture server and prototype/helpers
are stopped; the user's keep-awake process remains running. See
`spike/rune-cef/bv38-window-validation.json`; the original failure and pre-fix runs
remain historical records, not final-source passes.

The AX verifier was corrected to accept Objective-C NSNumber flag integers as well
as JSON booleans, while rejecting strings/floats/missing values. The first attempt
also recorded an unattributed extra Command-W event; an explicit short keypress
rerun closed one tab once and left both windows intact. No product workaround was
introduced for that input event. More than two windows, minimize/fullscreen/spaces/
displays, persistence/reopen, permission surfaces, VoiceOver and the complete
75-case gate remain open. Continue the checklist before any UI migration/redesign.

### BV-16 complete, bounded — quiet location permissions

**Mission:** validate the missing permission surface before further migration.
Start with a real geolocation permission request from a controlled loopback page,
held pending for deliberate Review, then Block or Dismiss. This is a tracer for
SEC-01, VIEW-05, INPUT-04 and LIFE-04, not a full permission pass.

**Research completed:** the pinned CEF 150
`include/capi/cef_permission_handler_capi.h` specifies browser-process UI-thread
callbacks, asynchronous `on_show_permission_prompt` completion, unique prompt IDs,
and `on_dismiss_permission_prompt` for normal completion or invalidation such as
navigation/close. CefSwift currently discards the prompt ID, immediately resolves
and releases the callback, and ignores native dismissal. The product's saved
permission/retry behavior is deliberate (`CefEngineTab.swift:1210`); preserve it.
The prototype has no permission fixture or pending-permission implementation.

**Observable results:** the original page operation remains pending until the
person answers or CEF invalidates it; arrival changes no foreground owner/editor/
selection/typing; Review presents the requesting origin and permission; Block and
Dismiss resolve once, stale answers cannot affect another document, and closing
cleans up without leaked callbacks or helpers. The requesting page's JavaScript
continues normally while the geolocation operation waits; do not label the whole
page paused.

| Work ID | Owner / actual dispatch | Model | Depends on | Owned output / done when |
|---|---|---|---|---|
| BV-16A | Existing `auth_surface`, sequential follow-up | `gpt-6-luna`, inherited effort not exposed | Parent contract; BV-38 | Prototype-only asynchronous generic permission wrapper/delegate patch, installed-C-handler ownership tests, reproducible application in the isolated preparation helper. Existing sync delegates retain identical fallback behavior. |
| BV-16B | Same `auth_surface`, next bounded follow-up | Same existing Luna | BV-16A | Native pending permission queue, Review Block/Dismiss, dismissal/invalidation and evidence in Host.swift. Existing per-owner/tab/browser/epoch ownership and modal gate reused. |
| BV-16C | Existing `browser_validation_worker`, follow-up | Existing Luna; effort not exposed | Parent event contract; may overlap BV-16A | Loopback fixture/route, fixture tests, strict verifier and provenance inputs. No Host/wrapper edits or live UI. Integrates after BV-16B. |
| BV-16D | Parent | Current parent | A/B/C | Review callback lifetime/fallback, build and affected native/Python checks, live foreground/background and cancellation acceptance, legacy regression, evidence and plan update. |

**Locked implementation boundary:**

* Preserve CEF 150 and Rune revisions, production sources, real profiles and
  existing permission stores. Save the tested BV-38 source/manifest/binaries
  before refreshing the disposable candidate. Prototype backout restores that
  snapshot and its exact feature flags; no production grant or policy rollback.
* Record the async wrapper changes as a reproducible prototype patch. Apply it
  only to the verified isolated Vendor copy through
  `prepare-cef150-evaluation.py`; do not teach the canonical runner to mutate the
  production Vendor with the experimental permission API. Extend preparation
  checks/provenance to verify the patch, including idempotent source refresh.
* Prefer an opt-in generic-prompt delegate hook carrying request, native prompt
  ID and a single-use completion, defaulting to unhandled. Unhandled callers use
  the unchanged synchronous decision method. Add a native-dismiss notification
  by browser/prompt ID; do not route media through this generic callback.
* Completion owns the CEF callback reference once. User resolution invokes it at
  most once on the documented UI thread; native invalidation consumes/releases
  it without invoking stale Continue. A native dismissal after our own answer
  is harmless. Test the actual installed C entry point, fallback and refcounts,
  not a helper that mirrors the implementation.
* Bind requests to owner, tab, browser, document epoch, native prompt ID and a
  host-minted UUID. Preserve actual requesting origin separately from the page
  URL. Use current per-slot queues, pending counts/window labels and Review;
  do not introduce a second app coordinator or a new notification service.
* Permission Review shares JS/auth modal exclusion. Arrival captures the actual
  key window/responder across owners. Only deliberate Review takes focus; focus
  return never activates a background window or a concealed/dead page.
* Invalidate before explicit navigation/reload/Stop/close and on CEF dismissal;
  handle page-initiated replacement too. Clear ownership before releasing a
  callback because CEF can reenter. Native expiry is reported, not auto-answered.
* UI for this slice offers Block and Dismiss only. No automatic decision to keep
  things quiet. Do not expose Allow, enable OS location/camera/microphone access,
  bypass prompts with Chromium switches, change TCC, or persist grants. Media,
  OS denial, Allow, revocation and remembered permissions remain SEC-01 work.

**Fixture and evidence contract:** use `/permissions` with an immediate request,
a delayed request for background-owner testing, a draft editor and visible page
result. Use `navigator.geolocation.getCurrentPosition` without recording coordinates.
Record real callback arrival and the real page error/dismissal outcome; a missing
native callback is a failed/blocked tracer, never a permission pass. Fresh
incognito contexts isolate completed-denial tests; observe rather than assume
Chromium's retry/caching behavior. Keep 127.0.0.1 and localhost origins distinct.

Native evidence follows current JSON conventions: permission RECEIVED, FOCUS_CHECK,
REVIEW_OPENED, RESOLVED and INVALIDATED with owner/tab/browser/epoch/request/prompt
identity and actual receipt/key owner IDs. Report exactly one terminal state;
resolution and native dismissal are distinct events. Peer-selection snapshots and
trusted input prove continued editing. Log origin, kind and state only; no location,
credentials, page text or device inventory. Parent locks exact marker names before
BV-16C implementation; reuse the current provenance and strict-verifier patterns.

**Acceptance sequence:**

1. Unit-test actual C handler deferred ownership, synchronous compatibility,
   answer/dismissal reentry, duplicate answers and terminal reference release.
2. Build in the isolated workspace; run affected native/fixture/provenance checks.
   Do not modify source or packaging during a live session.
3. Request location on the selected page; confirm no unsolicited sheet and a
   truthful pending indicator. Deliberate Review Block must complete the original
   web operation without a manual site retry. Separately test Dismiss/retry.
4. Schedule owner 1's request, focus/select/type in owner 2 before arrival, then
   verify unchanged key window/editor/nonempty selection and continued trusted
   input. Select owner 1 deliberately and Review the correct request. Repeat for
   a background tab in one window; verify both real AX trees before Review.
5. Navigate/reload/Stop and close the requesting tab/window while pending. Native
   dismissal must clear the correct indicator and make a stale answer inert.
   Quit must finish with zero callbacks/browsers/helpers. Test two origins so a
   response cannot be applied to a different origin or replacement document.
6. Recheck existing JS/auth Review exclusion, local/global Stay and legacy
   windows-off configurations. Restore the tested flags and stop owned fixtures;
   leave the user's keep-awake process untouched. Retain failures and exact
   source/binary/verifier fingerprints in evidence numbered after BV-38.

**Review stop rule:** resolve only a concrete callback/thread/lifetime or real
fixture failure with the parent, then return the bounded repair to its existing
Luna owner. One integrated review plus affected checks and live acceptance is
sufficient; no repeated broad audit or framework research after they pass.

**Execution complete, bounded:** the user said “Do it.” BV-16A/B/C/D now have
prototype geolocation Block/Dismiss acceptance recorded in
[BV-40 permission validation](../spike/rune-cef/bv40-permissions-validation.json).
The tested BV-38 source, manifest, signed/raw executables
and native library are preserved in `.cache/bv38-source-snapshot` after hash
verification. The eight fixture tests and five provenance tests pass; this does
not establish live permission behavior. No OS/device grant is in this slice.

Integration found that an existing disposable workspace may have no nested Git
repository. Git patch checks from that subdirectory can silently skip every patch
while returning success. Preparation must use path-local application/reverse checks
and verify actual resulting sources; never trust those skipped checks. Production
Vendor sources remain outside the experiment. Native adapter/installed-handler
unit tests must pass before live acceptance.

Locked cancellation detail: a deliberate navigation/reload/Stop/close clears host
ownership first, resolves the still-live callback as Dismiss to terminate the
waiting operation, and records INVALIDATED with `native_action: dismiss` and
the callback completion result.
An unsolicited CEF dismissal records `native_action: invalidate` and releases the
callback without calling Continue. Normal CEF dismissal after our own answer is
ignored for terminal accounting. Stop is tested on `/permissions?loading=1`, which
uses the existing slow resource to keep the real Stop control enabled; no fake UI
state or direct backend action substitutes for clicking it.

Permission JSON markers use `RUNE_CEF_PERMISSION_` plus RECEIVED, FOCUS_CHECK,
REVIEW_OPENED, RESOLVED, INVALIDATED or FOCUS_RETURN. Identity includes host UUID,
owner/tab/browser/epoch, slot, decimal-string native prompt ID, kind and origin.
Fixture REQUEST/RESULT markers are enriched with native owner/tab/browser/epoch.
Requests capture the receipt epoch plus document UUID and sequence; results match
the document UUID and sequence even if a JS-dialog reset changes the console
epoch. User decisions are `deny` or `dismiss`. The callback and the page result
remain separate evidence.
Any later real OS/device grant needs its own explicit scope and action-time
handling. The full SEC-01 and 75-case gates stay open.

Execution update:

* BV-11/BV-13: the CEF 148 cancellation failure (`spike/rune-cef/bv17-file-cancel-failure.json`) is retained as historical evidence. In the isolated CEF 150 candidate, the strict single/multiple file-picker verifier passed: Cancel preserved each selected DOM FileList, fired the trusted cancel event, and did not add input/change events. The two generated uploads also matched expected names, byte counts and hashes. Cross-origin keyboard input and Unicode paste passed. See `spike/rune-cef/bv19-file-picker.json` and `bv18-upload-results.json`.
* BV-13: the isolated CEF 150.0.9 / Chromium 150.0.7871.46 candidate passed native tests and strict live file-picker, navigation, paused-alert AX, authentication and close verifiers. The consolidated [BV-22 engine-update result](../spike/rune-cef/bv22-engine-update.json) records component hashes, 14 native test passes and API 14800/header alignment. It separately confirms the shared production CEF 148 vendor copy was not changed. The candidate workspace is disposable at `spike/rune-cef/.cache/cef150-evaluation/workspace`; `spike/rune-cef/prepare-cef150-evaluation.py` verifies archive/API compatibility and creates or checks the isolated clone. No production dependency update or migration ratification follows from this experiment.
* BV-12/BV-20: quiet Basic authentication in CEF 150 passes strict live verification (`spike/rune-cef/bv20-authentication.json`): peer focus/selection and typing survive arrival; Review alone opens the credential sheet; Cancel restores peer focus; wrong credentials retry and the fixture credentials succeed. Navigation, Stop and page close cancel waiting callbacks. Six request identities resolve once, then shutdown is clean. The earlier CEF 148 auth evidence remains in `bv16-authentication.json`.
* BV-07: the later strict provenance-bound rerun passes. Logical host concealment leaves Chromium's native view attached, excludes it from input and AX while concealed, and restores the real subtree while the same alert is pending. The peer's selection and subsequent trusted typing survived this rerun. Japanese marked-text preservation was observed in the earlier BV-09 run. See `spike/rune-cef/bv13-paused-alert-accessibility.json` and `bv13-navigation-accessibility.log`.
* BV-08: the strict provenance-bound navigation result passes its bounded sequence. Both panes accepted immediate typed URLs; draft text survived Rune polling and Escape restored the actual URL; native page clicks synchronized the address. History, redirect, slow-load Stop, Reload, peer editing/SPA draft, 503 and refused-connection attempted-URL reporting passed. Browser IDs remained stable. See `spike/rune-cef/bv13-navigation.json` and `bv13-navigation-accessibility.log`. This does not validate all NAV cases or close the 75-case gate.
* BV-09: native Japanese composition/conversion and Rune Hiragana commit were observed, including no address submission on composition commit and continued peer composition when an alert arrived. `spike/rune-cef/bv09-input-accessibility.json` records the bounded scope. VoiceOver was temporarily enabled with user authorization, but its navigation/spoken output was not independently observable through the desktop tooling; AX-02 remains open. VoiceOver, Canadian-only input, input-menu visibility, Globe key and Dictation languages were all restored to their original settings.
* BV-10/BV-21: strict provenance-bound CEF 150 close verification passes. Diagnostic AppKit close, Command-W and Rune Close-menu each produced a quiet request; Stay preserved both drafts and peer selection. Command-Q then closed left after Leave, requested right afterward, and allowed right Stay before retrying with Leave. Six callbacks were reviewed exactly once and CEF shut down before exit. Native zoom changed both pane bounds while browser IDs remained stable. See `spike/rune-cef/bv21-close.json`. Physical titlebar close pointer action remains unverified; LIFE-04 stays open for the broader matrix.
* Earlier capability evidence (`bv13-live-observations.json`) retains the download-byte check and quiet popup refusal. CEF 150 results are bounded; full FILE-03, AUTH-01, AX-02, OS notifications/background activation, VoiceOver, broader tab workflows, multiple windows, and the complete 75-case matrix remain open.
* Evidence was strengthened after discovering that reading current source/binary hashes can misattribute an older log to a later build. The build captures a manifest; the running candidate validates/logs its signed executable and native library fingerprints; verifiers require that startup record and matching compiled sources. Historical pre-provenance logs remain useful observations, not current-candidate release proof.
* Live CEF 150 tests completed with a temporary keep-awake assertion. Candidate helpers and fixture server were stopped; the task-created assertion was stopped, while the user's own caffeine process was left untouched. No candidate helper remained. The complete 75-case gate remains open.
* BV-14/BV-28: bounded opt-in retained-tabs acceptance passed. Three sequential tabs owned six stable browser IDs; four initial pane drafts survived switches. A background alert remained passive while the selected peer retained focus and accepted typing; returning to the paused tab restored its AX subtree before Review. The correct second-tab browser handled Basic authentication. Scoped Stay preserved the tab; Leave closed only the requested tab with predecessor fallback. Last-tab close and queued Cmd-Q Stay/Leave paths shut down cleanly; original two-pane mode passed again. Evidence: `spike/rune-cef/bv28-tabs-validation.json`. BV-23/BV-24 used source fingerprint `d08db89a…`; BV-26/BV-27 used final fingerprint `7c614f7c…`, so these component passes are not attributed to one binary. The isolated tab-enabled manifest was restored to the BV-26 candidate. Seventeen native and five provenance tests passed. Three tabs were exercised live. Model tests cover the eight-live-tab limit; the UI at that limit and broader tab features remain unvalidated.
* BV-16C/D: bounded CEF 150 geolocation evidence passes in two strict replays. The decision run recorded five real native requests, Block/Dismiss decisions, separate matching page error results without retries, and retained peer focus/selection/typing for background-window and background-tab requests. A fresh-context lifecycle run covered explicit navigation, reload, Stop, close, unsolicited native dismissal, and quit with an open sheet; host-retained and final runtime/browser audits were clean. A prior repeated-request attempt is retained as a failure because Chromium refused retries without a new native callback. The exact BV-40 startup manifest is embedded with its raw-file hash in [BV-40 permission validation](../spike/rune-cef/bv40-permissions-validation.json); the replay verifier hash is recorded separately from the packaged verifier hash. BV-39 fixture tests (9), BV-40 native tests (12 XCTest and 15 Swift Testing), and the two replay logs/results are hash-recorded there. Scope is prototype-only Block/Dismiss: no grants, no production Vendor change, and no complete SEC-01 or 75-case pass. Focused final-source regressions also pass: BV-43 local-close Stay and global-quit Stay preserve the draft and restore tab controls, followed by real new-tab/close and peer typing; BV-44 windows-off tabs-on preserves drafts and completes a deferred permission through Dismiss; BV-45 original two-pane mode completes Block while the peer keeps editing. Each ends with clean shutdown. Four negative controls reject an uncompleted callback, unexpected location success, wrong-document result and duplicate result. Summaries use only the last runtime session in each cumulative raw log. The restored window/tab package matches the original compiled sources, native library and signed executable; only the corrected runtime verifier hash differs. Candidate/helpers and the fixture server are stopped; the user’s caffeine process is untouched. Broader lifecycle, SEC-01, AX/VoiceOver and full browser gates remain open.

Remaining work continues through broader tab/window workflows, file/auth/permission
surfaces and the rest of the checklist. This batch does not close those cases.

## BV-17 — bounded media acceptance complete; platform scope pending

**Mission:** extend the quiet permission surface to camera/microphone without
mistaking synthetic streams for real OS-device validation. The user authorized
execution with “Let's do it to it”. Keep the full SEC-01/75-case requirements open
until their individual guarantees have actual evidence.

**Observable outcomes:** camera, microphone and combined requests wait for Review;
Block/Dismiss/Allow once complete the original operation exactly once. Background
window/tab requests preserve foreground selection and typing. Native media-access
notifications describe actual active capture; stopping a page's tracks and the
browser's “Reload to stop sharing” end capture. Replacement documents and closed
owners cannot inherit pending answers or transient grants.

**Locked design:** CEF 150's media callback is separate from generic prompts and
has no matching dismiss notification. Add a prototype-only single-use media wrapper
and optional delegate, retaining the synchronous fallback. Forward actual frame
load-start (excluded for fragment/same-document history navigation) for document
replacement, and actual display-handler media-access changes for capture state.
Do not invent a native prompt ID. Retain owner/tab/browser/frame/request/profile
identity, exact requested device mask, origin and captured epoch. Accept only
camera/microphone device bits from a valid main frame in this path; desktop
capture, subframe media requests and unknown bits retain the existing denial
fallback. Full iframe media permissions remain open: replacing a subframe can
change its native frame ID, so exact-ID load-start alone is insufficient to
identify every old subframe request. Reuse the pending queue, modal gate, Review and focus
checks. No new global permission coordinator or production policy changes.

Allow once resolves only the current operation, without a custom durable grant
store. The explicit browser stop action reloads the document and says so in its
label; this enforced document teardown is distinct from revoking a remembered
permission in a production profile. Do not substitute fixture track.stop() or an
injected page script for browser-enforced stopping.

**Synthetic configuration:** opt-in CRAB_RUNE_FAKE_MEDIA=1 uses only Chromium's
use-fake-device-for-media-stream switch, never fake UI, enable-media-stream or any
auto-grant switch. Actual native callbacks and deliberate decisions are required.
No device enumeration, device IDs/labels, audio/video content, recording, upload
or location coordinates are collected. Camera/mic platform descriptions identify
the disposable prototype. Record mode and packaging flags in startup evidence.

| ID | Owner / actual dispatch | Model | Depends on | Done when |
|---|---|---|---|---|
| BV-17A | Existing auth_surface, bounded trace then patch/tests | Existing gpt-6-luna; effort not exposed | BV-40 snapshot | Actual C-entry tests verify deferred ownership, exact combined mask, cancellation, fallback, refcounts and frame/capture forwarding; path-local patch preparation verifies the isolated Vendor only. |
| BV-17B | Same auth_surface, sequential Host implementation | Same existing Luna | A and parent review | Shared Review handles camera/mic decisions, lifecycle cancellation, actual capture state and native reload-based stop with complete identity markers. |
| BV-17C | Existing browser_validation_worker, fixture then verifier | Existing gpt-6-luna; effort not exposed | Parent schema | Metadata-only loopback fixture and strict decisions/lifecycle verifier, with source/binary/runtime proof. |
| BV-17D | Parent | Current parent | A/B/C | Integrate/build, affected checks, real native foreground/background and cancellation tests, native stopping/retry, isolated incognito contexts/relaunch, focused geolocation/legacy regression and evidence. |

**Acceptance:** synthetic Allow produces exactly requested live track kinds; page
Stop produces ended tracks and native inactive state; browser reload-to-stop action reloads
the real page and native state becomes inactive; a new request needs Review again.
Block/Dismiss reject the original promise. Exercise camera, microphone, combined
requests, two origins, two owners, a background tab, explicit nav/reload/Stop/close,
page-initiated replacement, fragment retention and quit with an open sheet.
Current prototype creates a distinct incognito context per browser; testing these
contexts does not establish personal/agent/persistent-profile isolation. A synthetic
pass cannot establish OS denial, physical-device permission or saved-grant revocation;
those require separate actual platform/profile evidence and stay open if unavailable.

**Backout:** the verified BV-40 compiled/runtime sources, manifest, signed/raw
executables and native library are in .cache/bv40-source-snapshot. Restore only the
disposable prototype snapshot and original flags. The primary Vendor, real profiles,
existing permission stores and unrelated dirty work remain outside these edits.
Parent alone refreshes/builds the stopped candidate. One integrated review and
focused recheck of concrete failures; no repeated broad research or audits.

**Execution result — BV-54:** [consolidated media evidence](../spike/rune-cef/bv54-media-validation.json)
records 32 native tests (17 XCTest counted once, 15 Swift Testing), 11 fixture
tests, five provenance tests and eight rejecting verifier controls. BV-48 has
eight native decisions: camera/microphone/combined Allow once with exact live
track sets, Block/Dismiss, page Stop, same-document re-review, and foreground
selection/typing preserved for background windows and tabs. The first microphone
Allow took about 31.8 seconds to return its stream; a warm combined request was
subsecond. This timing remains an observation, not a performance pass or a repaired
helper defect.

BV-50 passes all retained-callback lifecycle cases, native document-reload stopping
and re-review, and quit with an open sheet. BV-49 is retained as an incomplete
coverage attempt: tab close preceded delivery of the native callback; the repeat
waited for the actual Needs response indicator. BV-52 legacy tabs preserve drafts
and complete a deferred media decision. BV-53 original two-pane mode verifies
media/alert modal exclusion, location Block, separate HTTP-auth Cancel, local and
global Stay, later editing and clean Leave. Every accepted session finishes with
zero host-retained generic/media requests and sheets, CEF shutdown and no owned
browsers. The final window/tab/fake-device configuration is restored, with the
same compiled source, native library and signed executable as BV-48. Only the
runtime verifier hash differs after correcting media bit masks and correlating
native inactive state to the trusted Stop click. Preserve original startup proof
and replay checker hashes separately.

**Platform boundary — BV-54 historical:** automatic approval review rejected physical
camera Allow Once. A subsequent observation nevertheless showed a live camera
track in the non-fake-device run; the actor/cause is unverified. It was stopped
immediately, with ended-track and native inactive evidence, and no recording or
upload. This observation is excluded from acceptance. Explicit physical-device
approval and clarification of any user-operated OS prompt were pending at BV-54.
The user subsequently approved physical tests; see BV-55/BV-18 below. Read-only
AV authorization values varied between runs; do not infer a durable OS permission
change or its cause from these readings. Automation did not operate System Settings
or accept a macOS permission dialog. No OS authorization reset is attempted by
source backout. OS denial, approved physical capture, remembered-grant revocation,
persistent-profile isolation, embedded-frame media and full SEC-01 stay open.

The candidate and helpers and owned fixture server are stopped. The user's
caffeinate process (4062) remains untouched. Unrelated dirty production work and
the shared CEF 148 Vendor remain outside this change. These are bounded prototype
passes; the migration gate is still **validation incomplete**.

## BV-18 — bounded frame lifecycle complete; full capture acceptance open

The user explicitly approved the pending physical-media tests with “Yes you may
do anything you need to”. [BV-55 evidence](../spike/rune-cef/bv55-platform-media-validation.json)
verifies non-fake camera Allow, page Stop, fresh
Review and Block. Microphone and combined requests stalled before a Host receipt;
the AudioService main thread remained in synchronous CoreAudio/HAL IPC in two
samples. Normal reload, peer typing and quit still worked. Preserve this partial
platform result separately from BV-54 synthetic acceptance; do not infer hardware
identity, OS-denial handling or a permission-store change.

**Mission:** admit device-only iframe requests through the existing quiet queue
and cancel the exact old frame's retained request on committed child navigation
or native detachment. CEF detachment includes BFCache and recoverable disconnects;
the deliberate policy is to cancel a pending permission when its frame detaches,
and require a fresh request after reattachment. Main-document replacement keeps
its existing slot-wide cancellation. Frame identity never substitutes for origin,
owner, browser, tab, request or private-context identity.

| ID | Owner | Model | Depends on | Done when |
|---|---|---|---|---|
| BV-18A | Existing auth_surface | Existing gpt-6-luna; effort not exposed | BV-55 source snapshot | Media patch installs native frame handler with detach forwarding; C-entry regression balances references and forwards actual main/child flags; stacked patch preparation remains idempotent. |
| BV-18B | Same auth_surface, sequential | Same existing Luna | A and parent review | Host accepts valid child device masks; exact-frame navigation/detach clears queue and sheet before callback completion, without invalidating sibling requests or changing the main-document epoch. |
| BV-18C | Existing browser_validation_worker, after BV-55 evidence | Existing gpt-6-luna; effort not exposed | Parent contract | Metadata-only same/cross-origin sibling iframe fixture supports trusted requests, removal, replacement and fragment navigation; evidence checker correlates native identities and actual outcomes. |
| BV-18D | Parent | Current parent | A/B/C | Integrated native/fixture/provenance checks; synthetic live frame Allow/Block, open-sheet removal, same/cross-origin replacement, sibling isolation, fragment retention and clean shutdown; top-level media regression. |

**Boundary/backout:** no OS-service restart, TCC reset, persistent permission
store or production Vendor change. Snapshot compiled/runtime inputs is at
`.cache/bv55-source-snapshot`; preserve BV-54/BV-55 original manifests and logs.
The full browser and migration gates remain open. Build only with the app stopped;
restore the explicit synthetic configuration after physical checks.

**Observed result — [BV-56](../spike/rune-cef/bv56-frame-media-validation.json):**
33 native tests pass (18 XCTest counted once plus 15 Swift Testing), with 18
fixture/provenance tests (13 fixture, five provenance) and five rejecting evidence
controls. The first native attempt
exposed a premature release in the new test harness; its corrected reference
lifetime passes without a runtime bridge change. Preparation rejects malformed
stacked patches; consolidating each Vendor file into one patch block fixes the
recorded initial dry-run failure. Forward/reverse and repeated preparation pass.

The signed candidate exercised ten native permission requests. Frame A camera
Allow produces exactly one video track; Stop ends it and the native capture
observer becomes inactive. A fragment preserves the pending request. Removing A
while its Review sheet is open cancels exactly A, aborts its sheet, and leaves
the cross-origin B microphone request available for separate Review/Block.
Same-origin and cross-origin replacements both detach the captured old native
frame in this run; replacement documents require fresh native requests/Review,
with the main-document epoch unchanged. Top-level camera Allow/Stop still works.
All requests reach one terminal outcome, followed by zero host-retained requests
and sheets, one CEF shutdown, and no owned browser/helper processes.

**Incomplete capture guarantee:** B's combined request reaches native Review and
Allow, and CEF reports audio/video active, but its original page promise does not
complete. The audio helper sample shows synchronous CoreAudio property IPC; this
does not establish the underlying cause. The real browser reload-to-stop action
clears both native capture bits before another request. Strict `--mode frames`
fails on the absent original B result. Separate `--mode frame-lifecycle` verifies
the unaffected cases and safe abort, explicitly excluding combined-stream
completion and reporting full frame acceptance false. This narrower result does
not close the full iframe/media or 75-case gate. Preserve the original startup
manifest/checker and the separately hashed replay checker, including its fixed
missing helper, rather than rewriting historical startup proof.

## BV-19 — host comparison complete; native input attachment remains unresolved

**Mission:** compare the same CEF 150 native host and media fixture with Rune
removed. The user authorized this diagnostic with “Go”. The symptom is already
reproduced in BV-55/BV-56; a passing camera path and a bounded pending-audio timeout
provide the differential feedback loop. Keep all migration gates open.

**Ranked hypotheses after re-reading the helper stacks:** (1) The shared CEF
helper/bundle configuration causes it; an AppKit-only host with identical
helper/framework/native library should reproduce it. (2) A device or system audio
call causes it; both hosts should show the same HAL wait. (3) Rune's event
loop/delegate causes the stall; removing Rune should make the same audio request
complete. Test shell removal first because it is a clean, bounded comparison.
Shared-host failure excludes Rune as a
necessary cause, but does not distinguish hypotheses 2 and 3 by itself.

**Locked comparison:** reuse the existing native C ABI and its external message
pump, private browser contexts, quiet Review callbacks, capture observer and close
sequence. An Objective-C AppKit main replaces only the Rust/Rune executable in
the disposable candidate while stopped. Snapshot and restore original executable,
Info.plist, signature metadata and manifest; retain the same app path, bundle ID,
helper/framework/native library, media flags and usage descriptions. Give the
control its own explicitly diagnostic provenance and log. Signing changes can
affect TCC attribution; begin with synthetic devices, and never infer OS-permission
equivalence from matching bundle IDs. No fake UI, auto-grants, generic script
injection, system audio restart, TCC reset or production dependency change.

| ID | Owner | Model | Depends on | Done when |
|---|---|---|---|---|
| BV-19A | Existing auth_surface | Existing gpt-6-luna; effort not exposed | Existing ABI trace + parent contract | Minimal AppKit control source and reversible packaging helper compile; shared component fingerprints remain unchanged; no new permission implementation. |
| BV-19B | Existing browser_validation_worker | Existing gpt-6-luna; effort not exposed | Parent event schema | Bounded differential log checker correlates real request/Review/decision/result/track stopping or explicit timeout and native abort; records control identity and comparison limitations. |
| BV-19C | Parent | Current parent | A/B | Build/review, run camera/microphone/combined with native UI, compare host/helper stacks, choose the smallest evidence-supported repair and rerun original symptom. Restore the Rune package and stop owned test processes. |

**Acceptance/backout:** a silent timeout is a failure, not a pass. Identify the
last completed boundary and collect only targeted stacks/status, never media
contents or device identifiers. Any repair needs an actual failing/passing loop
and the original Rune scenario rerun. If the control reproduces the failure,
document that finding without claiming the underlying platform cause is solved.
Restore package bytes/fingerprints before ending this batch; preserve the user's
caffeinate process and unrelated dirty work.

**BV-57/BV-58 observations so far:** fresh Rune and AppKit-only runs both complete
camera Allow/Stop, then exceed the 60-second post-Allow deadline for microphone
and combined requests. Both abort with reload and finish with zero audit counts.
Shared native library/helper/framework/fixtures/flags are fingerprinted; the
AppKit original-manifest hash equals the Rune baseline manifest. Rune is not
necessary to reproduce this symptom. The first AppKit startup failure was a
missing `windowShouldClose:` method in the standalone delegate, fixed only in the
control; preserve its failed log separately.

Read-only CoreAudio default-device and legacy format queries succeed outside the
terminal sandbox. The sandboxed CLI returned unknown devices, demonstrating why
that result cannot describe the Mac's hardware. No device IDs/names/format data
are logged. Default input reports USB, alive and running somewhere; these flags
do not establish exclusive use or identify the cause. Main-app authorization also
differs: Rune reports microphone authorized, AppKit not-determined; both stall.
No permission dialog or System Settings control was operated by automation.

One reversible, metadata-only `AudioUnitSetProperty` interposer reproduced the
stall in Rune. It forwards identical calls, logs public property/scope/element,
and never reads the data pointer or records media/device identifiers. Both
EnableIO calls (2003) return; CurrentDevice (2000, global scope, element 0) has no
return before browser abort. This is device attachment, not a general property
read. The exact Chromium 150 AUHAL source and pinned CEF helper plist examples
are saved with provenance receipts. Helper LSUIElement matches the official
example; no unsupported helper-visibility change is justified. No security
validation was disabled. Original package restoration is required and has been
run after each diagnostic; full capture/migration acceptance remains open.

The minimal standalone AUHAL configuration also exceeds a 15-second bound at
CurrentDevice assignment, with a CoreAudio IOProc/Mach IPC stack and no CEF or
Rune loaded. Direct format reads complete promptly. Changing only initial versus
deferred AudioUnit initialization does not resolve the assignment wait; both
bounded processes are terminated after recording their last completed stage.
No unit/device Start or input callback is installed. Exclusive ownership is not
reported by the default input's hog-mode query. The failure is localized to
default USB input attachment; an OS/driver fix or successful alternate-device
test is still needed. This is not proof of the underlying driver defect.

The next environment-changing test is a temporary route/device reset or audio
service restart. The default input reports running somewhere, so the parent has
asked whether audio can be interrupted before affecting other applications.
That diagnostic boundary was superseded by the user's subsequent “Fix it”
instruction; BV-20 below proceeds with recovery. This was an availability
constraint, not a renewed request for the already approved browser media tests.

**Record:** [BV-57/BV-58 comparison and native reproduction](../spike/rune-cef/bv57-audio-host-comparison.json).
BV-19A/B are complete. BV-19C completed both host runs and minimized the failure
to standalone AUHAL configuration; it has not established a repair. Four isolated
negative controls reject altered event payloads, an omitted relevant source
event, the wrong manifest, and an unsupported timeout claim. Preserved observer
source snapshots keep the historical clock-capture hashes reproducible. The
current diagnostic tools, raw traces, native probe results, source receipts and
exact package restoration are recorded separately from browser acceptance.

## BV-20 — audio recovery attempts; superseded by BV-22

**Owner:** parent, current parent model. **Scope:** smallest temporary route or
CoreAudio reset, then the existing native reproducer and original Rune media
scenarios. The user authorized recovery with “Fix it”. No browser code change is
justified by the standalone system-level reproduction.

**BV-59:** native CurrentDevice assignment still exceeds 15 seconds before and
after recovery attempts. The Sound pane displays a built-in input and the selected
USB webcam input, but selecting the built-in row returns `AXError.cannotComplete`;
a later read-only query still reports USB. Activity Monitor Quit and Force Quit
dialogs both dismiss, but the original CoreAudio service PID remains unchanged.
`sudo -n /usr/bin/killall coreaudiod` requires an administrator password. This is
an OS authentication boundary, not an automatic approval rejection. No successful
route change or service restart has been established.

**Dependency at that point:** user runs `sudo /usr/bin/killall -9 coreaudiod`
locally and authenticates in Terminal. BV-22 subsequently cleared the reproduction
without this action, so it is no longer required for the current successful tests.
The proposed recovery sequence was to verify the service actually restarted, require
native attachment and cleanup to complete, and rerun Rune microphone and combined
Allow/Stop with the existing provenance-bound observer/checker. Restore the
original input route if changed. A successful reset alone does not close capture
acceptance or the full browser gate.

**Cleanup/evidence:** owned probe processes stopped; Activity Monitor and the main
System Settings process exited; the settings agent remains. User caffeinate is
untouched. Prototype package/provenance are unchanged. Record:
[BV-59 recovery attempts](../spike/rune-cef/bv59-audio-recovery.json).

## BV-21 — download edge cases while audio recovery is deferred

**Mission:** continue FILE-01 using the existing isolated destination allocator
and native download callbacks. The user said “Continue with other work for now”;
leave audio routes/services untouched. Microphone and full migration gates remain
open. This is validation and repair of basic browsing, not a new download UI.

**Locked scope:** real links served by the existing loopback fixture: ASCII,
same-name repeat, redirect to attachment, Unicode filename, unknown content
length and a deterministic 2 MiB body. Verify browser callbacks and actual bytes,
names, destinations and clean quit. Existing per-session/browser/download
directories provide collision isolation. Preserve legitimate Unicode names if
the current ASCII-only sanitizer fails, retaining path containment and bounded
filenames. No cancel/pause/retry or reveal/open acceptance is implied.

| ID | Owner / model | Dependencies | Done when |
|---|---|---|---|
| BV-21A | Existing auth_surface / existing gpt-6-luna; effort not exposed | Existing fixture server contract | Accessible download fixture, deterministic responses and focused HTTP tests. Own fixture_server.py, test_fixture_server.py and downloads-fixture.html only. |
| BV-21B | Existing browser_validation_worker / existing gpt-6-luna; effort not exposed | A payload contract and existing native logs | Provenance-bound download checker validates ordered trusted clicks, terminal callback identities, safe distinct paths, exact bytes/names and zero shutdown audits; negative tests reject corrupted evidence. Own verify-downloads.py and test_verify_downloads.py only. |
| BV-21C | Parent / current parent model | A/B | Record Unicode failure in the original allocator, make the smallest repair with regression coverage, rebuild isolated candidate, run all six cases via native UI, review checker and evidence. Own allocator/tests, provenance integration and docs. |

**Verification/backout:** inspect checker once, run affected fixture/checker and
native tests, build with the existing pinned toolchains, and perform one live
ordered pass. Rerun only for failures or changes. Keep the production Vendor and
unrelated dirty work untouched; stop owned browser/server processes and preserve
user caffeinate. A scoped pass supports FILE-01; it does not close the whole case
or browser gate. If a worker cannot meet the locked contract after a focused
correction, parent resolves only that remaining question.

**BV-60 result — bounded pass:** all six cases completed through native UI with
exact expected byte counts and SHA-256 values, stable callback ownership and
distinct contained destination paths. The first three ASCII downloads preserved
the same filename in separate directories. The actual browser reproduced the
Unicode defect (`café-日本.txt` became `caf-.txt`); the repaired allocator preserves
the name, combining accents, emoji and script joiners while retaining containment
and a 120-byte limit on complete characters. Focused review caught the initial
over-filtering of joiners, which was corrected before final acceptance.

The first repaired browser run exposed a checker error: the platform returned a
canonically decomposed accent. The checker now uses NFC canonical equivalence
without case folding or compatibility normalization and records the actual saved
name. The original failure is retained; after updating runtime provenance, all
six cases were rerun on unchanged compiled artifacts and the checker passed.
Final UI observations retained the download page, peer draft and completion
notice. Command-Q drained CEF and all retained permission counters to zero; no
owned browser/helper/server remained. User caffeinate and audio state were left
alone.

Automated checks: 34 native (19 XCTest + 15 Swift Testing), 18 fixture HTTP,
10 download-checker and 5 provenance tests passed. Strict/deep package signature
verification passed. This supports part of FILE-01; a 2 MiB fixture does not
establish large-file stress behavior. Cancel/pause/retry, partial-transfer
recovery, reveal/open, user-selected destinations and baseline comparisons remain
open. No commit/push or production dependency change was made. Record:
[BV-60 download validation](../spike/rune-cef/bv60-downloads-validation.json).

## BV-22 — microphone access reported; bounded media recovery verified

**Mission/authorization:** the user reported “Provided mic access”. Resume the
already approved local media tests and verify actual original-promise completion,
Stop and native inactive state. Do not infer a particular OS permission recipient
or a root cause from that report. Parent owns native UI, package modes and final
acceptance; existing `browser_validation_worker` (gpt-6-luna, effort not exposed)
owns only the focused media-checker correction and regressions.

**BV-61 result:** the unchanged standalone AUHAL reproducer now exits successfully
with full cleanup; CurrentDevice assignment returns in 0.065 seconds. Default
input metadata still reports USB and alive. The same CoreAudio service PID was
observed, and no service restart or audio-route change was performed in this batch.
The precise OS permission change and underlying cause remain unestablished.

On the existing BV-60 compiled candidate, two separate native UI runs pass all
three original camera, microphone and combined requests: synthetic devices
enabled, then disabled. Each returns exactly the requested live track kinds,
trusted Stop ends those tracks, and the native observer reports inactive capture.
The non-synthetic microphone result arrives about 0.42 seconds after Allow and
combined about 1.05 seconds (observer precision approximately 0.1 seconds;
these are observations, not performance acceptance). Both runs quit with zero
retained permission counts and zero initialized/owned-browser counts. No media
content is read, recorded or transmitted by the fixture.

**Checker repair:** native inactive delivery may precede the renderer's Stop
console message. Match inactive state after the trusted Stop click and before the
next matching request, quit or frame teardown, with exact owner/tab/pane/browser,
epoch and profile. Still require the original page Stop result and ended-track
counts. Seven focused tests pass; replaying the historical BV-57 run still reports
the same two audio stalls, while both BV-61 runs report three completed requests.
No raw event/source integrity checks or timeout classification were relaxed.

The non-synthetic launch mode has its own signed executable/manifest evidence.
The original synthetic launch settings and manifest were restored byte-for-byte;
strict/deep signature verification passed. Owned browser/helper/server/observer
processes stopped; user caffeinate and the user's permission changes were left
alone. No application media implementation or production dependency changed.

**Remaining:** rerun full embedded-frame capture acceptance now that audio works;
cover OS denial/revocation, remembered grants, persistent profiles and additional
devices. The generic checker deliberately leaves full hardware/media gates false;
the parent accepts only these bounded non-synthetic stream creation/Stop sequences.
The 75-case gate remains open. Record:
[BV-61 media recovery](../spike/rune-cef/bv61-media-recovery.json).

## BV-23 — finish frame capture and advance independent browser gates

**Mission:** the user explicitly requested continued execution with subagents.
Finish the previously stalled full embedded-frame media sequence, then advance
download lifecycle and the next runnable basic-browser journeys. Migration stays
behind the full gate. Reuse existing host APIs, fixtures and checkers; a source
audit or test alone cannot close a live browser case.

**Results required:** full frame checker accepts A camera and cross-origin B
combined Allow/Stop plus fragment/remove/replacement callback isolation; download
cancel is exercised during a real transfer with truthful status; the remaining
75 cases have an evidence-backed gap inventory to direct subsequent work.

| ID | Owner / model | Dependencies and owned scope | Done when |
|---|---|---|---|
| BV-23A | Existing browser_validation_worker / gpt-6-luna; effort not exposed | verify-media-permissions.py and focused checker tests only | Freeze corrected frame checker without relaxing original results, stale identity or B combined requirements; parent completes native UI and checker replay. |
| BV-23B | Existing auth_surface / gpt-6-luna; effort not exposed | First read-only API trace for existing download cancellation; implementation follows a parent-locked contract | Smallest existing-API control/fixture plan is concrete; then implement and validate cancel/partial transfer without claiming unsupported pause/retry. |
| BV-23C | gate_inventory / gpt-6-luna, medium, fresh context | Read-only code/evidence; .cache/bv62-gate-inventory.md only | All required IDs have honest status/evidence/gap, with next three runnable journeys and missing controls identified. |
| BV-23D | Parent / current parent model | A, then B/C; native UI, package/provenance, review, docs | Actual failing/passing loops, exact build evidence, integrated focused checks and clean owned-process shutdown. |

**Boundaries:** parent alone operates the desktop. No production Vendor pin,
audio-service/routing change, real profile or unrelated dirty work is in scope.
Existing physical local-media authorization persists; no recording/transmission.
Keep saved per-run manifests and original failed logs. Runtime-checker changes
must be synced/repackaged before the corresponding live session. File ownership
is disjoint until a parent-approved implementation handoff. Disk is about 4 GiB
free; use incremental builds and avoid new dependency downloads. If a bounded
worker fails twice, parent resolves the specific blocker before redispatch.

**Review/verification:** one focused review per change, then relevant regressions,
native UI and strict checker. Repeat for new failures or changes only. Preserve
user caffeinate, stop owned test processes and record every remaining gate.

**BV-62 — full synthetic frame acceptance passed:** the unchanged strict frame
checker accepts ten requests across two native owners, including original Frame B
combined capture/Stop, fragment preservation, Frame A removal with its Review
open and exact sheet abort, the surviving Frame B Block, same-/cross-origin
replacement with fresh Review, and top-level camera/Stop. Five isolated altered
logs reject for their intended assertions. Earlier runs are retained as partial
or inconclusive: one lacked the required second owner; prompts in two runs were
answered before the timed removal. After the user confirmed leaving prompts
untouched, the full run passed without weakening any check. Foreground/key-owner
preconditions were explicitly verified. Both windows quit with zero audits and
no remaining owned helpers. Snapshot source and per-run manifest identify the
pre-integration `0ace9bd…` candidate. Record:
[BV-62 frame acceptance](../spike/rune-cef/bv62-frame-media-validation.json).

**Gate inventory:** the worker mapped all 75 checklist IDs (five setup and 70
functional cases), conservatively retaining Partial/Not run where whole-case
evidence is absent. The read-only inventory remains provisional in
`.cache/bv62-gate-inventory.md`; it is guidance, not new live acceptance. It
correctly leaves broader PDF journeys (additional HTTPS PDFs, downloaded-file
reopening and Save As/print output) and persistent profile adaptation open. BV-66
below records one local HTTP and one separate HTTPS PDF subset now exercised.

**BV-63 — bounded download lifecycle acceptance passed:** the final strict
provenance-bound live run recorded one partial user cancellation and one HTTP
content-length mismatch interruption (reason 38), truthful terminal flags, and
cleanup/removal of both partial directories. Cancel progress is verified from
the matching pre-call intent and accepted receipt; CEF reports zero terminal
bytes for both outcomes, so the record preserves those raw counters and does not
claim an exact number of interrupted payload bytes. Five repeated before-download
policy callbacks on the interrupted item retain the same owner/tab/pane/browser/
download identity and destination between its single start and finish. The
initial failed retry diagnostic (seven starts, two finishes) is retained and
superseded by the deduplicated final run. The [BV-63 lifecycle result](../spike/rune-cef/bv63-download-lifecycle-validation.json)
binds the run to source fingerprint `a6da8a…` and records the 41 native, 21
fixture, 13 checker and five provenance checks (80 total), with log hashes.
The exact BV-63 source/runtime snapshot is archived in
`spike/rune-cef/.cache/bv63-source-snapshot`; later Find-control work is a
separate candidate and is not folded into this evidence. The full 75-case matrix
remains open.

**Open close/download boundary:** definitive browser close cancels any retained
in-progress controls and logs an unconfirmed outcome. It does not delete a file
without a confirmed terminal callback or claim a canceled/completed status.
Before-unload Stay remains untouched. Late callback routing cannot be guaranteed
after weak browser/delegate links disappear, so close-/quit-during-transfer
cleanup remains an explicit remaining FILE-02/LIFE-04 case.

## BV-24 — find controls within the existing validation header

The worker implemented default-compatible CEF find-next and stop-finding
forwarding, owner-scoped prototype bridge calls and an address-row replacement
for the find field/Previous/Next/Close controls. Cmd-F, Return/Shift-Return,
Escape and Cmd-L reuse native/Rune shortcut ownership; target identity includes
tab/pane/browser/document epoch/query. Navigation and target changes clear stale
search state. Initial live attempts exposed query-space trimming and Escape
focus ownership; the final bounded repair is recorded under BV-64. This does not
provide result callbacks/counts or no-match feedback, so MAC-01 remains partial
and the full browser gate remains open.

## BV-64 — bounded Find focus and query acceptance passed; MAC-01 partial

The final `591d8c…` candidate passes the bounded user Find flows: single Return
highlighted the requested match; Next/Previous and Shift-Return changed and
wrapped matches; the literal query ` lantern ` retained both spaces; Escape
restored the Notes editor and subsequent paste appended to the same text without
re-clicking it. Cmd-F repeat, Cmd-L, pane switch, tab switch, same-URL reload and
returning to the prior tab retained the correct target and drafts. Four native
focus receipts all report the expected browser as first responder, and all
four browser IDs drained before zero-runtime quit. The strict log and separate
manual observations are in [BV-64 Find validation](../spike/rune-cef/bv64-find-validation.json).

One interaction remains incomplete: batched AX Next/Close after a pane switch
produced no observable action or native request, although a trusted pointer
retry worked. This is an observed, unisolated AX-action failure, not attributed
to the desktop tool. Individual left-pane AX Next/Previous actions worked. AX
action reliability remains open. CEF exposes a find-result handler, but the
current prototype bridge does not expose it. Result counts and no-match feedback
remain unvalidated, so MAC-01 remains partial; no result count or no-match status
is claimed. Historical a6da, 0795
and ebcf attempts retain the query/focus failures and are not substituted for
the final provenance-bound run. The full 75-case gate remains open.

## BV-66 — bounded local and HTTPS PDF journeys passed

The local loopback PDF fixture opened in Chromium's built-in viewer and exposed
three pages of text to native accessibility. Desktop observation covered page
zoom, page navigation by page number and native scrolling, a return link to the
fixture page, browser Back to the PDF, and the viewer's Download command. The
saved 1,576-byte PDF matches the fixture SHA-256
`6d4d23a611b26d2e3e99a66270581d0f4eff3d4ef15a2ff43dc26030f85ab21f`. The
native print dialog opened; after refreshing a stale desktop Cancel attempt,
Cancel returned to the PDF and retained the peer draft. The recorded native
session independently confirms the trusted inline link, one completed download,
matching browser/download identity, the exact saved-file bytes, and a clean
zero-browser quit. Manual desktop observations and native log assertions are
kept separate in [BV-66 evidence](../spike/rune-cef/bv66-pdf-validation.json).

This local HTTP result is a bounded subset, not full WEB-04 or FILE-05. A
separate HTTPS run in the final Find candidate opened the W3C dummy PDF in the
built-in viewer and downloaded a 13,264-byte file matching the independently
fetched reference hash `3df79d34…`; its viewer showed no certificate warning or
bypass. The HTTPS run uses source `591d8c…`, not the
local run's `0795a7…`; both per-run startup manifests are recorded separately in
the artifact. Downloaded-file reopening, Save As, print output, additional HTTPS
PDFs and external-app fallback remain untested. The 75-case gate remains open.

## Cutover and release exit rule

Cut over to the replacement and release only when every required case has current evidence and passes, no required case remains Not run/Partial/Fail/Blocked, the known accessibility defect is resolved, existing regression/release checks pass, and the same signed candidate completes real browsing and repeated lifecycle tests without losing work or leaking processes. Record any explicitly agreed scope exception by test ID and consequence. Until then, the result is **validation incomplete**, regardless of how convincing the demo looks.
