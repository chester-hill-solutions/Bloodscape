# Field notes 9 and 10 — reconciliation (2026-11-01)

Source: [FIELD-NOTES-9.md](../FIELD-NOTES-9.md) (native selects, stale builds, durable tab ids) and
[FIELD-NOTES-10.md](../FIELD-NOTES-10.md) (Google Drive through the crab surface). Both sessions ran
against `dist/CrabScape.app` at 1.0 after the 10:19 rebuild, so `select_option` was present and the
"unknown tool" finding in note 9 was already a stale-bundle lesson rather than a missing verb.

This pass fixes three gaps with a stable repair, pins a fourth rule that was already in the code, and
partly explains a fifth finding; the unexplained half is recorded as open rather than claimed. It adds
no helper rows.

| Finding | Delivered / remaining |
|---|---|
| FN9 §2 — `set_field` on a `<select>` writes a value no option holds, leaving no selection | **Fixed.** The fixed field-write script checks the option list **before** mutating. A single-select value that no option carries is `status: refused`, dispatches no events, leaves the previous selection intact, and names `select_option` with the visible label. A multi-select with any missing value is refused the same way. Option **labels** stay out of the error (they are page-authored); only the count and the caller's own value appear. Tests: `CefFieldScriptTests` (refusal + surviving selection, and the matching-value path). |
| FN9 §4 — a live `tb_*` handle fails on `set_pane_width` | **Partially addressed; the identity-loss half is open.** Entry-time canonicalisation of a live `tb_…` to `si_…` predates this pass; the pass moves the predicate to the model (`Workspace.itemID(matching:)` over `SidebarItem.matchesIdentity`), pins the positive path, and adds the **negative** policy test for a `tb_` pointing at a personal tab. That does not explain the note's `si_52ed9ef9` becoming unresolvable after a rearrange — a loss of model identity, not an alias lookup — which stays open below. Tests: `AgentConversationTests` (positive `set_zoom`, negative profile denial), `BrowserSnapshotTests` (the resolver). |
| FN10 §1 — a Drive file row is not addressable: `get_element_handles` returns only controls | **Fixed with a scoped read.** `get_element_handles` takes an optional `selector`; when present, every visible match becomes addressable, including a plain-text `<strong>` row with no interactive role. Elements now report `tag`, `id` and `name` where the page has them, so repeated rows can be told apart by identity. An invalid selector is `invalidSelector`, never an empty list. The default *selection* is unchanged; the payload gains the identity fields. Tests: `CefElementActionabilityTests` (scoped plain row + identity; invalid scope), `PageReadTests` (scope reaches the engine; invalid; unsupported backend), `EngineElementHandlesReportTests` (wire), `BrowserSnapshotTests` (payload). Live: `scripts/field-notes-9-10-smoke.sh`. |
| FN10 §2 — `click_at` takes DOM points, not screenshot pixels | **Fixed by making the conversion available, with the full-page limit stated.** `screenshot` reports `css_width`/`css_height` — the captured area in CSS pixels — beside the image's pixel dimensions. For a **viewport** capture those describe the view the image covers (a classic scrollbar gutter may occupy its last pixels), and a content point converts with `css_width / width`; the smoke checks that conversion with a real click. For a **full-page** capture the height is the document's, so y is not a `click_at` point. Tests: `AgentScreenshotTests` (viewport and full-page CSS area carried); live smoke (viewport conversion + full-page document size). |
| FN10 §4 — `list_downloads` reports zero after a Drive download | **Partly explained; the dotfile is still open.** The empty list is consistent with profile scoping (SR-9), and the new assertion pins that a recorded download carries the tab's profile. That does **not** explain the `.com.chesterhillsolutions.crabscape.*` temp filename: `decideDownload` chooses an explicit sanitised path, and an agent-controlled tab is denied outright — so the download path itself remains an open measurement below rather than a settled "not a tracking bug". The descriptor summary, result note and `AGENT-SURFACE.md` now say the list is profile-scoped, which is the part that is established. |
| FN9 §3, §5, §8, §9; FN10 §3, §5, §6 | **Left as session knowledge or open.** `select_option` remains the only reliable auto-postback select primitive; detection is by page title; reference-format parsing is external; coordinates are re-read, never cached. The wedged-tab state, folder-view double-click and `press_key` modifiers are recorded as open items below rather than claimed. |

## Why the scoped read, not a new verb

The outline already sees a Drive row and `wait_for_selector` can already mint a handle for one node.
The missing shape is **batch**: a listing has many rows that share a class and no identity, and a
single-element selector per row is both expensive and fragile. A scope on the existing handle read
answers exactly that question, keeps one handle-minting registry, and leaves the default *selection*
unchanged — so the interactive list does not suddenly fill with page prose. (The default payload does
gain `tag`/`id`/`name` on every element; the change is additive, not byte-identical.) Identity is
`tag`/`id`/`name`, not a selector: a class can move to another row after a re-sort, and promising a
stable selector is the overclaim `FIELD-NOTES-8.md` N7 warned against.

## What the screenshot actually knows

The page reports CSS pixels; the renderer is driven through a view whose size is in native points;
the page zoom factor is the ratio, and the delivered image may then be downscaled to
`max_pixel_size`. `css_width` is therefore the one honest conversion. The **viewport** value is the
view (`view.bounds / zoom`), which may include a classic scrollbar gutter; a content point still
converts with `css_width / width` because the content starts at the image's origin. The **full-page**
value is `Page.getLayoutMetrics` width × clamped height, and its height is the document's, so a
full-page y is **not** a `click_at` point. A backend that cannot measure the area reports nothing
rather than a plausible zero. The live smoke checks the viewport image/content mapping at 1.2× zoom
(including a converted point that clicks the intended row) and asserts the full-page document size,
its clamp and its delivered-image bound.

## Open, with the next fixture

1. **The download dotfile — narrowed.** The ordinary person-profile path is now measured by
   `scripts/download-smoke.sh` (a `Content-Disposition: attachment` file and a blob download with
   `download="photo.jpg"`): both land under their chosen names, complete, with **no** Chromium temp
   sibling. So the Drive dotfile is not the destination policy or a blob download as such. The
   remaining hypothesis is an interrupted/finalising download (the three files were complete but the
   app may have quit or reloaded before CEF's rename), or a Drive-specific download path. Next
   fixture: a slow download followed by an immediate quit, inspecting the directory for
   `.com.chesterhillsolutions.crabscape.*`. No rename heuristic is added without that repro.
2. **External relay supervision** and native-select cancellation remain as recorded in
   [field-notes-8](field-notes-8.md).
3. **Drive's folder-view double-click only selects** while search-result and file double-clicks behave
   differently. That is site behaviour, not a verb bug; if it needs product support it is a click
   *semantics* decision (double-click activation), not a coordinate change.

## Follow-up pass — 2026-11-01

The three reachability gaps left open above are closed or measured:

- **Stale bundle is visible.** `agent-status.json` now carries a `build` block — app version, build
  number, tool count and a SHA-256 digest of the sorted tool names. `crab status` prints
  `build: 1.0 (…)`, and `crab doctor`/`status` warn when the app's digest differs from the catalogue
  the CLI was built from, including the case where the record has no `build` at all ("this build
  predates the check"). That is the `FIELD-NOTES-9.md` §1 failure made visible without opening the
  socket. Tests: `AgentStatusTests` (agreeing, mismatched and absent build).
- **A wedged tab is honest.** A page read that times out records `lastPageReadTimedOutAt` on the tab;
  `get_tab` publishes `live.unresponsive: true` and `last_page_read_timed_out_at` even when
  `is_loading: false, progress: 1`, and a later successful read clears it. That is the §5 state, not
  a guess about the network. Tests: `PageReadTests` (recorded, cleared) and `BrowserSnapshotTests`
  (payload).
- **Identity survives a pane rearrange.** `AgentPageActionTests` now asserts that
  `set_pane_width` leaves every durable `si_…` id unchanged. The field note's lost id was therefore a
  stale client/handle, not a model re-mint; the alias canonicalisation remains the caller rule.
- **`press_key` takes modifiers and single-character keys.** `⌘E` is `key: "e"`, `modifiers: "cmd"`;
  named keys accept modifiers too (`Shift+Tab`). An Option combination macOS treats as a dead key can
  reach the page as `key: "Dead"` — the modifiers are still delivered, which the live smoke checks
  with `e|true|false` for Cmd+E. Unknown modifiers are refused by the catalogue and again by the
  controller; a backend that cannot send modifiers throws `unsupported` rather than silently sending
  the unmodified key. Tests: `CooperationTransportTests` (validation), `AgentPageActionTests` (the
  event carries the character, native code and flags), and `field-notes-9-10-smoke.sh` (real CEF).


## Structure pass

A follow-up quality review pushed the implementation toward fewer concepts without changing behavior:

- **One element-read query.** The engine seam had grown four `requestElementHandles` overloads plus a
  `supportsScopedElementReads` boolean to disambiguate `nil`. It is now one
  `EngineElementQuery(frameID:scope:maxHandles:)` returning `EngineElementRead?` —
  `.handles` / `.unsupported` / `nil`. The overloads, the forwarding defaults and the capability flag
  are deleted; CEF implements one method.
- **Identity has one home.** The `si_…`/`tb_…` predicate lives on `SidebarItem.matchesIdentity`;
  `Workspace.itemID(matching:)` is the lookup, and the snapshot projection reuses it instead of
  carrying a second copy.
- **One selector limit.** The 4 KiB cap is in `requireSelector`, so every selector tool shares it;
  the inline cap in `get_element_handles` is gone. The scope note no longer echoes the selector.
- **Capture geometry has one owner.** `CefPageCapture` attaches the viewport's CSS size; the tab
  supplies the size and no longer assembles a capture itself.
- **Scripts are out of the tab.** The fixed injected scripts moved to `CefInjectedScripts`
  (855 lines, pure string builders tested with JavaScriptCore), cutting `CefEngineTab` from 1,841 to
  1,003 lines.
- `invalidSelector` is a `Bool` with a decoding default, not a nullable tri-state.

## Validation

- `swift test` covers the new scripts and seams (see the test names in the table). The full
  repository gate is `./scripts/check.sh`.
- `scripts/field-notes-9-10-smoke.sh` launches a scratch app and a loopback fixture and proves:
  three repeated plain-text rows are addressable with tag/id/name; the unscoped read is unchanged; a
  passage handle clicks the row the page saw; an invalid scope is refused as invalid CSS; an
  unmatched select value is refused with the selection intact; a matching value writes and verifies;
  `css_width` equals the outline's full-width box in CSS points and, multiplied by the 1.2× zoom, the
  same element's native box; and a full-page capture reports the document's CSS size, its clamp and
  the delivered-image bound.
- Multi-select refusal and the positive multi-select write are covered in `CefFieldScriptTests`; the
  negative alias/profile test is in `AgentConversationTests`.
- It is part of `scripts/local-smoke.sh`, so the acceptance runs against the same bundle as the
  existing field, frame, full-page and VAN checks.
