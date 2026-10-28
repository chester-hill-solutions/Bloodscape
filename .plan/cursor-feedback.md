# Cursor feedback

Status: complete. The verified local preview is `dist/CrabScape-Cursors.app`.
All 1,427 tests pass, with packaged and native interaction evidence below.

Authorized by the user's feedback after trying the pane workspace, their clarification to improve
both cursor surfaces, and their follow-up to drag from the pane header while clicking the dots.

## Acceptance

- [x] CF1: Give pane grips clear hover/drag/rejected states and restore the normal cursor after
  completion/cancellation. Preserve page input and the existing move rules.
- [x] CF2: Highlight dividers on hover/drag with reliable directional cursor ownership.
- [x] CF3: Show a distinct agent target with a compact last-action label. Retain exact point
  anchoring, existing visibility/clearing rules and non-interactive behavior; fit narrow panes,
  page edges and horizontally scrolled fixed-width pages. Support light/dark content and reduced motion.
- [x] CF6: Make pane title/icon/background areas draggable. Three-dot menus, close and agent
  buttons remain click-only. Require small movement before capture and exclude actual control bounds.
- [x] CF4: Verify focused regressions, full gates, real-renderer preservation/restart and native
  visuals/interaction in disposable fixtures, including forms and normal quit.
- [x] CF5: Reconcile usage/evidence and deliver the signed preview separately from the running app.

## Decisions

Native pane/resize gestures share one bounded cursor owner. It suspends cursor rectangles only
in its owning window and restores them once on drop, Escape, removal, window closure, key-window
loss or app deactivation. Previously disabled rectangles remain disabled. There are no lingering
cursor-stack pushes. Dividers report frozen native-window deltas to existing geometry/undo code;
downward stacked drags correctly invert the native y axis. Cancellation drops transient geometry.

The agent's violet/white target retains its exact existing point. Fixed past-tense labels use an
opaque dark capsule, fit inside the visible page and never expose raw tool text. The marker hides
when the actual point is offscreen. It is clipped to its page and has no animation, expiry or input
hit testing. Fixed-width panes retain their original sizing and native scrollbar space.

A native header surface excludes resolved control anchors from both hit testing and cursor rects.
It waits for four points of movement, preserves active pane/focus on initial press, and passes input
through when control geometry is missing, incomplete or nonfinite. Plain background clicks are no-ops.
The outer Menu control is constrained to 24×24: its original flexible width had consumed blank header
space even though its label was small. Actual hosted compact/wide tests reproduce this bug without
that constraint, then pass with it restored.

No authority, page tools, focus rules, schema or global Mac settings changed. VoiceOver remains off.
The person's app/profile were untouched during implementation. All disposable fixture processes exit.

## Verification

- Focused interaction/placement/agent-visibility/termination checks passed 55 Swift Testing cases:
  `/private/tmp/crab-cursor-header-focused.log`. Two additional hosted-header regressions fail on
  the old oversized Menu hit area (four issues): `/private/tmp/crab-header-menu-red.log`.
- Final full gates pass **1,427 tests** (702 XCTest + 725 Swift Testing), build, engine/terminal seams,
  no-ambush gate/self-test and README count: `/private/tmp/crab-cursor-final-check.log`.
- Final bundle/client/icon/name and strict/deep signature checks pass:
  `/private/tmp/crab-cursor-final-bundle.log`.
- Delivered-package layout/forms/undo/actual restart pass:
  `/private/tmp/crab-cursor-shipping-layout.log`, evidence `/private/tmp/crab-pane-workspace-okctvzlk`
  (normal exit waits 0.04s / 0.70s).
- Cooperation and last-draft restart passed before the final Menu size-only correction:
  `/private/tmp/crab-cursor-header-cooperation.log`, evidence `/private/tmp/crab-coop-handoff-c51rxb00`
  (normal exit waits 6.48s / 3.69s).
- Native typed-action label, fixed-width mode, actual horizontal scrolling and offscreen hiding pass:
  `/private/tmp/crab-cursor-header-native-type.log`, evidence `/private/tmp/crab-pane-workspace-k19ls9uk`.
  Title dragging, local menu rotation, downward stacked resize and normal page input also pass.
- Final signed QA copy visibly verifies the marker on a dark page at a corner, compact/wide blank
  header clicks that leave menus closed, actual blank-header swaps and edge placement, compact/wide
  dots opening menus, menu action/Undo, and normal Unicode page input afterward. All original forms,
  browser/view/document identities survive; normal exit waits 0.94s:
  `/private/tmp/crab-cursor-shipping-native.log`, evidence `/private/tmp/crab-pane-workspace-biuyyv0o`.

The type fixture initially tried empty IME insertion to clear its disposable draft. Empty insertion
is intentionally a no-op; the helper now uses native Delete after Select All, matching the existing
fill action. Exact draft-line checks are retained. This changed no product input path.
