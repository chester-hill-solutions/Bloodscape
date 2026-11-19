# Pane workspace

Authorized by the user's “Go” after identifying pane dragging, drag-to-split and independent
orientation as the next browser milestone. This is the active execution plan for that work.

## Scope and acceptance

- [x] PW1: Persist a nested split layout while retaining existing pane, item and browser identities.
  Old flat rows/columns retain their order, proportions, active pane and viewport presets.
- [x] PW2: Move panes and sidebar tabs to left/right/above/below a target; center swaps positions.
  Each split group can change orientation independently. Drop previews explain the result.
- [x] PW3: Provide clear grab handles and menu alternatives; resize nested dividers live and commit
  one reversible edit per gesture. Reject stale, self and cross-space drops.
- [x] PW4: Keep page state, native browser hosts and authority intact during layout changes; preserve
  unfinished address edits. Undo/redo and closing/restoring panes retain nested layout.
- [x] PW5: Expose nested layout as additive read-only app metadata to connected clients.
- [x] PW6: Run focused regressions, full gates, packaged real-renderer layout/form checks, natural
  quit/relaunch and native drag/drop checks where computer control is available.
- [x] PW7: Reconcile product/architecture docs and package the verified result.

The key example is one large page on the left with two independently stacked pages on the right.
Moving a pane rearranges the existing live page; it does not navigate, reload or clone the page.
No new agent acting capability or profile access is introduced.

## Implementation decisions

- Keep `Space.content` as the pane records and spatial order, with a separate binary split tree
  referencing stable pane IDs. A split owns its direction and proportion. This extends the existing
  placement/content distinction instead of putting URLs or engines into the layout.
- Bump the workspace schema for nested layout; an older build must refuse a file rather than
  flattening and losing the person's arrangement.
- Render one flat set of stable pane hosts at calculated rectangles. Recursively nesting browser
  views would remount their SwiftUI parents when a pane changes groups and risk losing live state.
- Use a private in-app drag payload and explicit person actions. Website text and unrelated apps
  cannot masquerade as pane moves. Drag-and-drop must work over the native Chromium content.
- Keep the current external-agent, explicit sharing/consent and person-opened panel rules.

## Work allocation

- Domain/persistence/undo: pane tree, migration, normalization, invariant and recovery tests.
- Controller/UI: stable canvas, native drag/drop, preview, independent orientation, divider editing
  and menu alternatives, controller/geometry tests.
- Integration: disposable CEF fixture, live form identity, undo/redo, real quit/restart and additive
  read-only layout projection.
- Parent: plan progress, integration review, all gates, packaging and native QA.

## Verification evidence

The focused domain/undo, geometry/controller, existing pane context menu and browser operations,
snapshot wire/privacy/bounds and migration checks pass. The final implementation adds 22 model,
12 workspace, 7 native routing and 3 snapshot cases. The 19 workspace/routing tests passed before
diagnostic cleanup: `/private/tmp/crab-pane-gesture-tests.log`.
Final full gates pass: **1,411 tests** (702 XCTest + 709 Swift Testing), engine/terminal seams,
no-ambush gate/self-test, build and documented count. Log: `/private/tmp/crab-pane-final-check.log`.
One existing successful-selector test exhausted its two-second deadline under full-suite main-actor
contention, returning after two of its three fake responses. It passes alone in 73ms
(`/private/tmp/crab-selector-isolated.log`). Its success-path ceiling is now ten seconds; assertions,
separate deadline tests and product polling behavior are unchanged. The subsequent full run passes.
The debug package `dist/CrabScape-Panes.app` is rebuilt without drag diagnostics. Its bundled
clients, icon, names and deep/strict local signature verify. Build log:
`/private/tmp/crab-pane-final-bundle.log`. The usual `dist/CrabScape.app` is not replaced.
Real Chromium verification passes: 9 first-process checks and 3 restart checks, including native
frame geometry, local rotation/resize, swap/move, invalid drops, unchanged browser/view/document
identities, unfinished Unicode forms, dirty address/question drafts, native focus and sharing.
The exact nested tree, proportions, pane order, active pane and viewport modes survive real quit
and restart, with authority absent after restart. Both processes exit naturally (5.50s / 1.25s
observed waits). Evidence: `/private/tmp/crab-pane-workspace-9ge3nczr`;
log: `/private/tmp/crab-pane-final-live.log`.

The first rotation assertion compared bottom edges of browser content; a fixed-width pane's
horizontal scrollbar occupies 15pt there. Captured frames proved the rotated page tops align and
the left pane stays fixed. The assertion now checks actual top alignment and horizontal placement.
No product geometry change was needed for that test correction.

Native app selection by bundle ID timed out; selecting the exact temporary app path works.
The separate QA copy is `/private/tmp/crab-pane-native-qa-lew1j_oq/CrabScape Pane QA.app`
(`local.crabscape.paneqa`). Native menu rotation, right-group divider resizing and one-step Undo
are verified, with live forms intact. Actual OS drag delivery remains inconsistent: source events
arrive, the session and target are valid, but AppKit sometimes sends no destination callbacks.
Registration before drag and initial-press startup improved one attempt but did not make it
reliable. Tagged traces at `/private/tmp/crab-pane-workspace-wflnjcnx/app.log` show a successful
edge drop followed by a failed center drop even though hit-testing finds the registered target.

The replacement uses app-owned mouse dragging and a window-scoped registry of the existing
native anchors. Pane/sidebar moves stay within the current space/window and need no external
pasteboard or OS drag arbitration. Native press/drag/release now verifies edge placement, center
swap, sidebar-to-pane placement, sidebar reorder and outside release cancellation. Ordinary page
clicks and typing still work after cancellation. Local rotation, divider resize and one-step Undo
pass, including a 900×650 window. All three unfinished forms and browser/view/document identities
survive. The fixture exits naturally in 0.23s after the finish marker. Evidence:
`/private/tmp/crab-pane-workspace-t5d3uxt1`; log: `/private/tmp/crab-pane-direct-drag-native.log`.
`[DEBUG-pane-drag]` instrumentation is removed. The final package's separate signed QA copy
repeats actual edge placement, center swap, sidebar-to-pane placement, outside release cancellation
and ordinary page typing. All original forms/browser/view/document identities survive, and the
process exits naturally in 0.18s. Evidence: `/private/tmp/crab-pane-workspace-cv26ma84`;
log: `/private/tmp/crab-pane-shipping-native.log`.

Existing cooperation regression passed against the pane package, including saved last draft and
real quit/relaunch: `/private/tmp/crab-pane-cooperation-regression.log`, evidence
`/private/tmp/crab-coop-handoff-al77x3sk` (natural exits 2.03s / 0.90s).

Final delivered-package probes also pass:
- Layout/form preservation and actual restart: `/private/tmp/crab-pane-shipping-layout.log`,
  evidence `/private/tmp/crab-pane-workspace-flzkfinf` (natural exits 0.12s / 0.00s observed waits).
- Cooperation and saved draft restart: `/private/tmp/crab-pane-shipping-cooperation.log`,
  evidence `/private/tmp/crab-coop-handoff-3xckmmzo` (natural exits 0.34s / 0.40s observed waits).

All PW1–PW7 acceptance items are complete. Same-space, same-window moves are the current scope;
cross-window dragging and file drops remain outside this milestone. Test fixtures are stopped;
the person's browsing profile and usual running app are untouched.

A model test or programmatic move alone does not verify the native drag target above Chromium;
report those separately. VoiceOver stays off at the user's request.

## Rust port (2026-11-17)

The Rust application had the pane *list* but kept `paneLayout` as raw JSON. The
first port slice is now in `crab-state`:

- **Model** — `crab_state::PaneLayout` (`kind`/`paneID`/`id`/`arrangement`/
  `fraction`/`first`/`second`) decodes the same wire shape the Swift product
  writes, so a workspace saved there loads here and back.
- **Invariants** — bounded depth (64) and nodes (4 095), unique pane and split
  ids, usable fractions, 256-byte ids. A malformed stored tree decodes to `None`
  instead of failing the file.
- **Migration** — `PaneLayout::flat` projects a space's ordered panes into a
  balanced tree using each pane's `share` as a weight; a space without a tree
  reads through it, and the tree is not written back on load.
- **Repair** — `reconciled` drops panes that are gone and places new ones;
  `removing` collapses a split whose pane closed.
- **Geometry** — `PaneGeometry` resolves pane rectangles and divider frames at a
  content size with the 160 pt minimum and 6 pt divider, matching the Swift
  geometry, so a renderer gets frames without re-deriving the rules.
- **Agent projection** — the `pane_layout` metadata `crab-agent` publishes is
  now projected from the typed tree instead of re-parsing JSON.

- **Rendering** — the shell lays the active space's panes out at their
  `PaneGeometry` rectangles, gives each pane its own native CEF view and its own
  `on_layout` resize, and only paints pages whose pane is in the space. A
  `Split right` row in the sidebar footer splits the active pane through
  `WorkspaceDocument::split_pane`, so a person can see two live pages now.
- **Pane header** — each split pane carries a 24 pt header with its tab title, a
  click that focuses the pane (selects its tab, updates the address) and a close
  action. Closing a pane's tab removes the pane and the layout reconciles, so
  the remaining panes take the space back. A focused pane draws an accent
  border. Clicking the page itself still belongs to CEF, so focus comes from the
  header.

- **Rotate** — `PaneLayout::toggled_group` turns the smallest split that
  directly contains a pane onto the other axis, leaving other groups alone;
  `WorkspaceDocument::toggle_pane_orientation` stores it and `Rotate panes` in the
  sidebar footer applies it to the active pane.

- **Divider drag** — `PaneSplitGeometry::fraction_from_start` clamps a drag to
  both panes' minimums and refuses a move under half a point, and
  `PaneLayout::resizing` / `WorkspaceDocument::resize_pane_split` write it. The
  shell draws each split as a 6 pt draggable strip with the resize cursor and
  applies the fraction live. Live feedback updates the workspace as the pointer
  moves; per-gesture undo (the Swift contract) is not ported yet.

- **Equalize** — `PaneLayout::equalized` turns each split's fraction into the
  leaf count on its leading side, and `WorkspaceDocument::equalize_panes` stores
  it; `Equalize panes` and the `equalize_panes` control op apply it. Verified on
  a three-pane shell: 0.5 / 0.85 became 0.333 / 0.5.

- **Placement** — `PaneLayout::moving(source, target, position)` places a pane
  left/right/top/bottom of another (the centre swaps), rejecting unknown panes,
  the same pane, and a move that changes nothing. `WorkspaceDocument::move_pane_beside`
  stores it and the control socket exposes `move_tab_beside`. Verified on a
  running shell: the second tab's pane moved left of the first.
  **Still a model/control path only** — there is no drag gesture over the page
  yet (that needs a drag source in the tab list plus a drop target over native
  content).

- **Focus follows the page** — AppKit's first responder is the signal: when a
  pane's CEF view has it, the shell makes that pane's tab active (address and
  border follow) without taking focus back. Rune draws its own text fields, so
  "chrome owns focus" is not a reliable guard here; a page that is actually
  first responder wins. The control socket exposes `focus_page <item>` for the
  same transition. Verified live: focusing pane 1's page moved the active tab
  from pane 2 to pane 1.

- **Move tab left/right** — `PaneLayout::adjacent` finds the neighbouring pane
  in reading order and `WorkspaceDocument::move_pane_by` swaps the two positions
  (the centre form of a drop). `Move tab left` / `Move tab right` sit in the
  sidebar footer, and `move_tab left|right [item]` is a control op. Verified on
  a running shell: `[a, b, c]` with `c` active became `[a, c, b]`.

- **Pointer drop** — a tab row is the drag source and the pane header is the
  target (it is Rune-drawn, so it sees the pointer even though the page below is
  a native view). The header's own group axis picks the halves: left/right for a
  row group, above/below for a stacked one; `drop_side` is unit-tested, the drop
  shows a marker in the target header, and the release calls the same
  `move_pane_beside` the menu path uses.
  The gesture itself could not be confirmed with injected input in this run (the
  same synthetic-click flakiness as before) — it needs one human drag to
  confirm. The model path it calls is verified.

Still open for Rust parity: the packaged checks PW6 covers, the gesture
confirmation above, and click-away dismissal for the pane actions panel.


## Windows (W0 design, 2026-11-18)

Rune supports real multi-window apps: `rune::window::open_window(WindowSpec<S>)`
opens another window with its own state, retained tree, focus and clocks, and a
unique key; `WindowSpec::from_app` even supports child windows. The blocker is
not Rune — it is our `State`.

`State` mixed two layers until W1:

- **App-level** (one owner): the engine runtime (`Rc<RefCell<Option<CefRuntime>>>`),
  the workspace document and its file store, history/bookmarks/downloads writers,
  the agent endpoint and its clients, the profile registry, the `next_id` counter.
- **Window-level** (per window): `window`/`space` selection, `address` +
  validation, `draft`, `viewport`, `browsers` (each window shows its own tabs and
  therefore owns its own CEF views), `close_flow`, `pending_dialogs`,
  `pane_rects`/`pane_area`/`pane_origin`/`tab_row_rects`/`pane_header_rects`,
  `drag_tab`/`drop_preview`/`pane_menu`, `loading`/`page_error`,
  `observed_titles`/`recorded_visits`, `can_back`/`can_forward`.

A second window cannot share one `State`: `state.ui.window`/`state.ui.space` are
single fields, and the document is a plain owned `WorkspaceDocument`, so two
window views would fight over one "current space" and diverge on writes.

**Corrected 2026-11-19.** The sketch above assumed one `State` holding a
`BTreeMap` of window UIs keyed by `Cx`'s window key. Rune does not work that way:
`WindowSpec::new`/`open_window` build **a separate state value per window**
(`AppSpec::init` is `FnOnce`; windows may even use different state types), and
`Cx` carries no window key. So the split is two-sided: each window gets its own
`State` with its own `WindowUI`, and the app half must be shareable. W1 below
is what that changes in practice, and W2 is where the app half becomes `Rc`s.

### Slices

- **W1 — state split. Done 2026-11-19.** The window-level fields moved into
  `struct WindowUI` in `rust/crab-app/src/main.rs`, held as `state.ui`; the app
  half stayed flat on `State`. Every call site now reads `state.ui.address`
  while app-level ones still read `state.document`, so the two layers are
  visible in the field path, and Rust keeps field-level borrows
  (`&state.ui.browsers` beside `&mut state.ui.observed_titles`), which a
  `Deref`-to-window shortcut would have destroyed. 40 fields; 343 tests, fmt and
  `-D warnings` green; a packaged run was driven unfocused through
  `scripts/shell-control.py` (split, new tab, navigate, sidebar, equalize) with
  the same notices as `main`.
  The edit was type-driven, not textual: a script ran `cargo check
  --message-format=json`, took rustc's own `E0609` spans for `` no field `x` on
  type `&State` `` and inserted `.ui` at each field identifier, repeating until
  no such diagnostic remained (1,116 accesses across 19 files). Nothing else
  changed; the compiler proved every rewrite.
- **W2 — open a second window.** "New window" creates a `WindowID` in the
  document (the model already holds `windows: Vec<Window>`) and opens a Rune
  window whose `WindowUI` is fresh. The app half (`document`, stores, agent
  endpoint, engine, `next_id`) becomes a shared handle so both windows mutate
  one workspace; `sync_browsers` and the native page slot become per-window
  (each window's browser views attach to *its* NSView). Closing the last tab in
  a window closes that window; closing the last window quits, as the close flow
  already models.
- **W3 — per-window chrome.** Address, omnibox state, pane geometry and the
  approval/permission panels follow the window; the dock "reopen" reopens the
  last closed window (the close flow already queues it).
- **W4 — tab drag between windows.** Rune's `open_window` docs describe the
  "tab dragged out of its strip" case; it reuses the placement reducer.

The engine and profile contexts stay app-level: CEF runtimes hold the profile
contexts, and `create_browser_in_profile` attaches the view to the requesting
window's parent view.

## Tab row controls (2026-11-19)

The `Organize tab` panel is gone. Everything it held now lives on the tab's own row in
the tab list, where the person already is:

- **Rename** — the row's label becomes a field in place (`SidebarRow::renaming`, the
  same control the space and folder rows use). Double-click the row, right-click it and
  choose Rename, or use the row's `⋯`. Return or clicking anywhere else keeps what was
  typed; Escape puts the old name back. A blank name clears the custom title so the
  page's own shows. `tab_menu::poll` commits as soon as the field loses focus, which is
  what makes "click out and it saves" true without a Save button. There is no pair of
  `Earlier`/`Later` buttons, no `Save name`, and no `Cancel`.
- **Pin** — a tack appears at the row's end while the pointer is over it, and pins or
  unpins from there. Folder members do not offer it.
- **Close** — the row's status slot carries `×`: always on the tab in front, and under
  the pointer on the others (the kit swaps the `⋯` out for it).
- **Reorder** — drag a row onto another row: above its middle drops before it, below
  drops after (`WorkspaceDocument::move_tab_to`). Dragging onto a pane header still
  moves the tab beside that pane, so one drag handler serves both.
- **Menu** — right-click the row, or press its `⋯`. Rename, Pin/Unpin, Move to a
  sibling space, Close tab.

The context menu is a `rune_kit::Menu` at the press point, with the view wrapped in
`rune_kit::root` so its layer mounts above the shell. It is kept to 164 points wide and
right-aligned into the sidebar: the native page view paints above Rune content, so a
menu that reached past the chrome would be half covered.

The footer lost `Close tab`, `Organize tab`, `Split right`, `Split down` and
`New folder`; it is `New tab` only. Splitting moved into the pane's own `⋯` panel,
next to rotate, move, equalize and close. Folders still load and render in existing
workspaces, but the chrome no longer creates them, so the `New folder` action is gone
and `crab-state` keeps the folder operations for the model and its tests.
