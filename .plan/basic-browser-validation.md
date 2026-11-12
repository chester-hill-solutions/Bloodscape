# Basic browser functionality — required validation gate

**Requested:** 2026-11-11.\
**Status:** BV-01–BV-15 have bounded passes with documented limitations; BV-38 verifies two native windows and the Stay repair on one final source snapshot. The full 75-case browser validation gate remains open.\
**Applies to:** the macOS Rune/CEF candidate, compared with the current Swift browser.\
**Rule:** complete this gate before further migration, UI redesign, or new feature work. Work needed to build the validation harness and fix failures in this checklist is allowed.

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
  Measurement protocol: [ARD-03a](../MASTER-PLAN.md#ardia-adoption--prioritized-2026-11-11) applies Ardia's interleaved local-fixture methodology to this existing gate; it records engine/signing/occlusion differences and establishes repeatability before thresholds. This is validation support, not a new completed acceptance claim.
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

The Rune spike now covers one or two local pages in one native window. Bounded live evidence includes trusted input/clicks, native select and scrolling, two-pane resize/hide/show/close, mixed AX discovery/hit testing, five deliberate JS-dialog answer paths, ordinary window close, Finish and Cmd-Q. These observations support parts of the cases above; **none marks an entire browser category complete**. Website sign-in, files, full window workflows and actual VoiceOver have not passed.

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


Current authorized continuation: bounded retained tabs are complete; proceed to
separate native-window ownership.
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

Remaining work continues through broader tab/window workflows, file/auth/permission
surfaces and the rest of the checklist. This batch does not close those cases.

## Exit rule

Resume migration only when every required case has current evidence and passes, no required case remains Not run/Partial/Fail/Blocked, the known accessibility defect is resolved, existing regression/release checks pass, and the same signed candidate completes real browsing and repeated lifecycle tests without losing work or leaking processes. Record any explicitly agreed scope exception by test ID and consequence. Until then, the result is **validation incomplete**, regardless of how convincing the demo looks.
