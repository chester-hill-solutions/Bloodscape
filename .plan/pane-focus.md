# Pane focus and equalization

Authorized by “Do the needful” after the recommendation to build pane focus mode and Equalize Panes.
Baseline: the cursor/header preview passes 1,427 tests. This slice does not include release
certificates, layout presets, keyboard resizing or the separate endurance milestone.

- [x] PF1: Equalize existing nested layout by descendant pane count, preserving topology, split/pane
  identities and direction. Use one named reversible edit; already balanced/single layouts are no-ops.
- [x] PF2: Double-click a non-control header or use its menu/palette command to enter temporary
  focus. Escape/Restore Layout returns the exact saved tree and proportions without a reload.
- [x] PF3: Keep all native pane hosts mounted. Hidden pages/chrome/drop targets cannot intercept
  input; focused content fills the actual viewport. Preserve current-target drafts, authority and
  unrelated keyboard responders. Explicit selection keeps the selected pane visible.
- [x] PF4: Reconcile focus after closure, Undo, new tabs and space changes. Layout edits reveal
  their result. Transient focus stays out of workspace persistence and does not return after restart.
  Expose its pane ID as additive read-only app metadata.
- [x] PF5a: Run meaningful model/controller/native-host/snapshot regressions, all gates and packaged
  real-CEF preservation/equalization/focus/restart checks.
- [ ] PF5b: Verify physical native double-click/Escape/menu interaction when the Mac is unlocked.
- [x] PF6: Update documentation and deliver the automatically verified separate
  `dist/CrabScape-Focus.app`.

## Decisions and ownership

The domain worker owns equalization and placement Undo. The pane worker owns transient controller
state, native visibility, header gestures, rendering and person commands. The probe worker owns
disposable real-renderer checks and additive snapshot projection/wiring. The parent owns integration
review, plan/docs, final gates, packaging and native verification. Swift builds are serialized.

Equalization gives each branch the fraction represented by its descendant pane count. For one page
beside a stacked pair, that is 1/3 and 2/3 at the root, then 1/2 inside the pair. Divider thickness and
minimum sizes retain existing geometry behavior. It does not flatten the tree.

Focus is a controller/view presentation, scoped to the current space. It follows explicit active-pane
selection, ends on a space change or collapse to one pane, and does not change the configured layout.
Restore keeps the current active pane. Focusing the current page preserves unfinished address/question
drafts. Entering another page is an explicit person selection; hidden browser responders are cleared
only when necessary for input safety. No recurring redraw focus requests are permitted.

Overlay dismissal and active gesture cancellation retain Escape priority; otherwise Escape exits focus.
Header controls remain click-only, and the three-dot menu retains its 24×24 native hit area.

No new acting agent tool, authority, global Mac setting or workspace schema is introduced. VoiceOver
stays off. Verification uses fresh loopback fixtures and temporary profiles; the person's app/profile
remain untouched. New previews are not built over the currently running copy.

## Progress

Equalization source is frozen with eight new domain regressions. Focus/controller/native UI source
is frozen with eleven new cases. Snapshot projection adds two XCTest cases. The current source
count is 1,448 (704 XCTest + 744 Swift Testing). Real-renderer checks cover repeated focus/restore,
equalize/Undo, hidden-page input rejection, preserved native identities and authorized background
cooperation while a different pane is expanded. Transient focus is left on at quit to test restart.

The isolated focus suite passes 10/10: `/private/tmp/crab-focus-isolated.log`. The first aggregated
run exposed test-only problems: native sibling traversal order can change after zIndex, and global
accessibility hit testing in a never-shown window returns a generic root rather than a menu. A failed
assertion then caused Swift Testing to reflect the cyclic live UI graph. The test helper was sampled
(`/private/tmp/crab-focus-test-sample.txt`) and stopped. Assertions now capture small facts and compare
host-to-browser identity maps; actual native popup controls are matched to their header anchors and
checked for enabled state. Physical command routing remains a required visible-window QA check.
No product fix was needed for those diagnostics. All temporary debug output is removed.

Full gates pass: **1,448 tests** (704 XCTest + 744 Swift Testing), build, engine/terminal seams,
no-ambush gate/self-test and README count. Log: `/private/tmp/crab-focus-full-check.log`.
Model equalization, focus lifecycle, native host/controller/input guards and additive snapshot cases
pass. Packaged probe and physical native verification remain before the remaining acceptance items.

The isolated packaged run `/private/tmp/crab-focus-unique-live.log` passed three focus/restore
cycles, exact frames, native/browser/document identities, form/editor drafts and authorized background
cooperation, plus equalize/Undo/Redo. It reached the checkpoint with transient focus active, then missed
the natural-quit deadline; that is under diagnosis. The earlier non-isolated run's restored native frames
match the proportions of a window that changed from 1280×800 to 2399×1224. The unique app passed the
same code; the evidence does not identify the cause of that external viewport change.

The Mac locked before physical verification. The native fixture timed out without interaction;
this is not counted as a passed native check. Continue automated verification per the person's prior
preference, keep VoiceOver off, and leave physical double-click/Escape/menu routing explicitly pending.

Quit diagnosis found that browser callbacks finish within twelve milliseconds in both focused and
arranged modes. Intermittent delays occur later inside `cef_shutdown`; focus-off also misses the
ten-second deadline. No speculative shutdown behavior change was made. Temporary tracing is removed;
the remaining issue and actual slow stacks are in [CEF shutdown latency](cef-shutdown-latency.md).
The hidden-page cooperation probe now allows a bounded five seconds for authorized reads (a locked
background renderer replied just after the old two-second budget); product read defaults are unchanged.

## Delivery verification

PF5 is split into automated and physical acceptance because the Mac is locked and the person's prior
preference is to finish automated checks. Implementation and automated delivery are complete; physical
interaction acceptance remains pending and must not be reported as passed.

Final gates pass **1,448 tests** (704 XCTest + 744 Swift Testing), engine/terminal seams, no-ambush
gate/self-test, build and documented count: `/private/tmp/crab-focus-final-check.log`.
Final debug packaging passes: `/private/tmp/crab-focus-final-bundle.log`; the preview's deep/strict
local ad-hoc signature verifies. It is a separate local preview, not a signed distribution release.

The final real-CEF probe exits zero: `/private/tmp/crab-focus-final-live.log`, evidence
`/private/tmp/crab-pane-workspace-dkk61btj`. It uses a full copy of the final app with only QA bundle
identity/names and signatures changed, then a fresh temporary profile and loopback pages. Three focus
cycles preserve exact native frames, browsers, documents, Unicode forms and editor drafts; a legitimate
background read/fill on hidden A preserves expanded C's responder and authority. Equalize is one
reversible edit. The configured nested layout restores on restart, transient focus and authority do not.
Both launches exit naturally within the unchanged deadline (3.28s and 3.07s observed waits).
These successful exits do not resolve the separately recorded intermittent CEF shutdown latency.

Temporary Vendor tracing is removed, Python compilation and whitespace checks pass, and the person's
usual app/profile remain untouched. No physical menu/double-click/Escape pass, VoiceOver check,
release certificate, notarization, presets, keyboard resizing or endurance milestone is claimed.
