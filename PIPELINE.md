# crab-browser — the build pipeline

**What this file is.** [`ROADMAP.md`](ROADMAP.md) is the milestone *narrative* (M0–M7, what happened and
why); [`AGENT-SURFACE.md`](AGENT-SURFACE.md) is the *contract*; [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md)
is the *register*. This is the **queue**: the remaining work as ordered, gated slices, so the next action
is a decision already made rather than a fresh judgement each time.

It is also a **ledger**, and that is the point. Every slice below comes from a list the repo already
keeps — `CommandCatalog.unimplemented`, the README's "not built yet", `AGENT-SURFACE.md` §10's build
order, or the review register — and **landing a slice deletes its row from the list it came from.** A
queue that grows without ever shrinking is a wish list; the sources of truth are auditable, so this one
cannot quietly become one.

**The same work, on the other axis:** this file is *build order*; [`HANDOVER.md`](HANDOVER.md) is the
complete inventory **by area** (what a whole browser needs, subsystem by subsystem), plus the risks and the
open decisions. Use this to decide what to do next; use that to see the whole shape.

---

## Completed browser milestone — pane workspace

The user authorized pane dragging, drag-to-split and independently oriented groups on 2026-10-26.
The completed checklist and verification evidence are in [`.plan/pane-workspace.md`](.plan/pane-workspace.md).
The signed local preview is `dist/CrabScape-Panes.app`: live page moves, mixed nested groups,
undo/redo and restart restoration pass 1,411 tests plus packaged and native interaction checks.
Cross-window dragging and file drops remain outside this milestone.
The historical ledger below predates the cooperation, setup and recovery slices in `.plan/` and
must not be used as evidence that those completed features are still unbuilt.

## Completed polish — cursor feedback

The user requested clearer cursor UI for both pane interactions and agent actions after trying
the pane preview, then asked to drag from the pane header while clicking the three-dot menu.
The signed `dist/CrabScape-Cursors.app` includes both, with 1,427 tests and packaged/native checks
passing. Page input and existing authority/visibility rules are preserved. Evidence and scope:
[`.plan/cursor-feedback.md`](.plan/cursor-feedback.md).

## Implemented preview — pane focus and equalization

The user authorized the next visible improvement: temporary pane focus and Equalize Panes.
The checklist is [`.plan/pane-focus.md`](.plan/pane-focus.md). The separate signed local preview
`dist/CrabScape-Focus.app` passes 1,448 tests and packaged real-page focus/restore, equalize/Undo,
background cooperation, natural quit and restart checks. Exact arrangements and live native page
hosts survive; focus remains transient. Physical interaction acceptance is still pending.

Verification also found [intermittent CEF shutdown latency](.plan/cef-shutdown-latency.md) in both
focused and arranged modes. Browser closure completes promptly; final engine shutdown remains an
open reliability issue. Physical interaction QA is pending while the Mac is locked.

---

## The rules of the pipeline

1. **One slice, one gate.** A slice is not done until `./scripts/check.sh` is green *and* it names how it
   was verified beyond the tests — a live check, a measurement, or the specific test that would fail if
   the slice regressed. A slice that cannot name its gate is not a slice; it is a mood.
2. **A slice that changes a contract updates the doc in the same commit.** The docs are the product here,
   and a doc that lags its code is the failure mode this repo has found in itself twice.
3. **Prefer deleting a lie to adding a feature.** A dead shortcut, an advertised-but-unbuilt command, a
   payload field nothing can populate — each is worse than a gap, because it teaches the person to
   distrust the surface. This is why P0 is P0.
4. **Order: seams before their dependents, cheap-and-certain before large.** A feature built on a seam
   that is about to change is a feature built twice.
5. **Counted claims only.** "37 unimplemented" is checkable; "the UX is rough" is not, and a queue built
   on adjectives schedules nothing.

---

## The ledger today (measured, not recalled)

| Ledger | Count | Source |
|---|---|---|
| Commands in the catalogue | 79 | `Sources/BaseKit/CommandCatalog.swift` |
| …implemented in the controller | 54 | the `perform(_:)` switch |
| …**advertised and not built** | **25** | `CommandCatalog.unimplemented` |
| …of those, **advertising a shortcut they cannot honour** | **0** | `CommandRegistryTests.testShortcutBearingUnimplementedCommandsAreKnownByName` |
| README "not built yet" | multi-window · permission prompts | `README.md` |
| `AGENT-SURFACE.md` §10, still open | step 7's L3 confirmation for irreversible verbs · step 8 (tier 3, deferred by decision) | §10 |
| Open review items | none | `SECURITY-REVIEW.md` |

**There are no dead shortcuts left.** Six advertised keys did nothing; all six are now released or
implemented — `⌘N` / `⌘S` / `⌘P` released with S3 (the commands stay, drawn disabled, because the kit has no
page-save or print API and multi-window does not exist yet) and `⌘F` / `⌘G` / `⇧⌘G` implemented with S4. The
guard test now expects an **empty** set, so a new dead key fails it rather than joining a growing list.

---

## What the engine can actually do

A slice is only schedulable if the kit can carry it. This is measured against the vendored
`CefSwift 0.1.0` in `.build/checkouts`, because the alternative — planning a feature and discovering the
API is absent at build time — is how a queue turns into a list of apologies.

| Capability | In the kit? | Consequence for the queue |
|---|---|---|
| Find in page | `CefBrowser.find(_:forward:matchCase:)` — **no result callback, no `StopFinding`** | **Landed (S4)** as search + jump. The bar never shows a count. Dismissal is a best-effort empty search, because the kit exposes no stop and nothing at the seam can observe whether the highlight cleared. |
| Synthetic input | `sendKeyEvent(_:)` — takes `cef_key_event_t`; mouse events likewise | `click` / `type_text` are buildable, **but the seam needs its own CEF-free event type** (`EngineKeyEvent`), or CEF leaks above `EngineBridge` and the seam check fails. |
| Accessibility tree | `setAccessibilityEnabled(_:)` exists — **the handler that delivers the tree does not** | CEF's own AX tree is **unreachable**. So the element list is derived **from the DOM** instead: **landed as `get_element_handles`** (role, text, box), addressed by attributes the script writes into the page. |
| Audio **mute** | `CefBrowser.isAudioMuted` (get/set) | **Landed (S6)** as `cmd.muteTab` plus a context-menu row. Engine state only — never mirrored into the model, because the model cannot keep that promise. |
| Audio **playing** | **Nothing.** `cef_audio_handler_t` exists in C but is not surfaced | **No audible indicator and no auto-mute.** The payload field was *removed* (S5) rather than reported as a permanent `false`. |
| Print | Nothing | **⌘P was released (S3)**; the command stays, drawn disabled, because there is no print API to honour it. |
| Screenshot | Nothing | Not a slice. `spike/tools/cdp-drive.mjs` stays the verification path. |

---

## The queue

**Landed since this list was written:** `nextTab`/`previousTab` (⌃⇥ and ⌃⇧⇥), which cleared two of the
eight dead shortcuts; and two slices that were *not* on the list — **omnibox ergonomics** (⌘L and click
select the address, Escape leaves the field without stopping the load, clicking away restores the real
address, a trust indicator) and **new-tab focus**, both found by asking what muscle memory a Chrome user
arrives with rather than by reading the catalogue. That is the point of the ledger being measured: the
queue is where the work is decided, not where it is discovered.

**New-tab focus was two bugs, not one.** ⌘T only focused the address bar when the new tab had *no address*
(so a configured new-tab URL silently stopped focusing), and the focus lived inside `openTab` — the path
an agent's `open_tab` and a page's `target=_blank` also take, so either could move the person's cursor
mid-sentence. That second half is an `AGENT-SURFACE.md` §8 intrusion, not a polish item, and it is why the
fix moved focus to the *command a person invoked* rather than leaving it where a tab appears.

**S3, S5 and S7 landed together, because they are one shape: stop claiming what we cannot do.** The three
keys the kit cannot honour — ⌘N, ⌘S, ⌘P — were released, the commands staying in place and drawn disabled.
`is_audible` left the agent payload, because a field nothing can populate is a claim and not data (the
model keeps the slot for the day a signal exists). And `cmd.copyURLAsQuote` was built as the sibling of the
Markdown form that already existed.

**Then S2, S4, S6, S8, S9, S10 and S11 landed** — ⌘1–⌘9 tab selection, find in page (with no count, because
the kit has no result callback), tab mute, an undoable "tidy the sidebar", a cheat-sheet generated from the
catalogue, a sidebar reveal, and a toolbar toggle. The dead-shortcut set is now **empty**, which is the
first time that has been true.

**Then S12 landed** — `get_distilled_dom`, the first tool of the **read family**: a page's title, language,
headings and links, on the console channel `get_page_text` proved but bounded by a **node** budget the
*script* enforces rather than a byte cap in transit, because truncating JSON yields invalid JSON.

**Then S13 landed** — `get_element_handles`, so an agent can *find* what to act on: the page's addressable
elements with a role, text and a box. The handle table lives **in the DOM** (`data-crab-h` the script writes),
which is why staleness is detected by absence rather than by bookkeeping on our side — the hard part of this
slice is handled by *not* solving it in the model. Its script's real bytes were extracted from the Swift
source and run under `node` against a stub DOM, which is the only automated evidence available for a script.

**Then S14 landed** — `click` and `type_text`, over CEF-free `EnginePoint`/`EngineKeyEvent`, sending **real
input through Chromium's own pipeline**: focus, a move, then press and release at the box's centre — where the
box is *re-derived* immediately before the click, because the box from the read may be stale. A handle the DOM
no longer has is refused by *absence*. The cheap alternative — focus the element and set its value in a script
— was refused on purpose: it is synthetic input pretending to be real, and it would make the whole claim
vacuous. Page acting is its own seam (`AgentPageActing`) rather than a member of `AgentActionPerforming`,
because the latter exists so a mutation takes the *menu's* path, which is what gives it undo — and a click has
no undo entry.

**Then S15 and S17 landed** — `wait_for_selector` / `wait_for_load_state`, and `agent_action_completed` with the
implicit visible cursor. The waits return **evidence** and never hang; the load-state vocabulary is only the two
states the engine actually reports, with richer ones **refused rather than faked**; and a selector matching a
*hidden* element is distinguishable from one matching nothing. The cursor is drawn implicitly by the acting
verbs — an explicit `agent_cursor` *tool* is still deliberately not built, because it would be a verb with
nothing an agent can observe.

**Then Wave 4's SP5, SP7, SP11 and SP12 landed, with two shortcut defects fixed on top.** **SP5** gave pane
focus its own binding — ⌥⌘↓/↑, in layout order, wrapping, moving the *model*'s active pane so the accent
line and omnibox follow — chosen as the vertical siblings of the space switcher because ⌥⌘←/→ were already
spent on spaces (`HANDOVER.md` §7 carries the refusals). **SP7** put the space's `arrangement` and each
pane's `share` into `list_windows`, `get_active_context` and `list_spaces` — `appState`, with a `nil` share
rendered as an **absent key** rather than `0.0`. **SP12** made the four pane verbs reachable from a tab's
right-click menu, taking enablement and wording from the one `Command.unavailableReason(in:)` ⌘K uses. It
also **deleted** `cmd.expandSplitPane` and `cmd.separateFromSplit`; because `cmd.nextPane`/`cmd.previousPane`
were added in the same commit, the catalogue stayed at **79**, the implemented count moved 52 → 54, and the
unimplemented set 27 → 25 — all measured, and the ledger above is that measurement. **SP11** added
`CRAB_SUPPORT_DIR` (`HANDOVER.md` §1), which is what made SP10's migration check safe: a v3 fixture built
from the real workspace came back at `schemaVersion: 4` with tabs and pane order preserved, and the real
support directory was byte-identical before and after.

**Two defects in the shortcut path were fixed, not scheduled.** First, a chord the app handled was *also*
reaching the page: AppKit hands a modifier-bearing menu equivalent to the key window's view hierarchy (the
pane's CEF view) before the menu bar, so ⌥⌘↓ moved focus *and* logged the page's own `keydown`. A local
`NSEvent` monitor now claims a chord when it is advertised, available right now and modifier-bearing, and
performs it there, so the press has one effect; everything unclaimed still reaches the page. Second, that
claim swept up ⌘Z in a text field — with the address bar focused it **closed a tab**. ⌘Z/⇧⌘Z now require
`noEditableTextFocus` (`HANDOVER.md` §7), a requirement rather than a branch in the dispatcher. **The live
half of both is still owed, and is its own row below (S28).**

Sizes: **T** = trivial (one commit, no new behaviour), **S** = small, **M** = medium, **L** = large.
Each slice names the ledger row it deletes.

### P0 — delete the lies (**complete**)

Every slice landed: **S2** ⌘1–⌘9 · **S3** the three keys the kit cannot honour, released · **S4** find in
page · **S5** `is_audible` out of the payload · **S6** tab mute · **S7** `copyURLAsQuote` · **S8** an
undoable tidy · **S9** the generated cheat-sheet · **S10** reveal the active row · **S11** the toolbar
toggle.

The outcome worth stating: **nothing in the catalogue advertises something it cannot do**, and the guard
test asserts that as an *empty* set rather than a shrinking list — so a new dead key is a failing test
rather than a new row here.

### P1 — the read family (**complete**)

Every slice landed: **S12** `get_distilled_dom` · **S13** `get_element_handles` · **S14** `click` /
`type_text` · **S15** `wait_for_selector` / `wait_for_load_state`. What each of them *is* — and the limits worth
knowing — is described in [`HANDOVER.md`](HANDOVER.md) §4.N rather than repeated here.

### P2 — leftovers: the agent surface, and a verification still owed

| # | Slice | Ledger row | Size |
|---|---|---|---|
| S28 | **Verify the new shortcut behaviour live.** The dispatcher and the editing-chord rule are unit-tested; the live half is owed. In a **scratch instance** (`CRAB_SUPPORT_DIR`), with a *positive control in the same run*, check that a claimed chord stops at the app and adds **no** page `keydown`, that a plain ↓ / a letter / an unclaimed ⌘-chord still arrive, and that with the address bar focused and an undo stack non-empty ⌘Z undoes the *typing* with the tab count unchanged. The frontmost-guarded instrument this needs already exists — `spike/tools/wave1-window.sh` proves its own process is frontmost before every key and requires a *change* rather than a match, which is the positive control in the same run this row asks for. | `HANDOVER.md` §4.J | S |
| S30 | **⌘Z while a *page's* text field has focus runs the app's undo, not the page's typing.** ⌘Z/⇧⌘Z require `noEditableTextFocus`, which the controller reports from the **AppKit** first responder — a focused field editor. A page's own `<input>` lives inside CEF's view and is not one, so with the page focused the app claims the chord and its undo runs, where a real browser lets the page's field undo the typing. That is the *documented intended split* (`HANDOVER.md` §4.J), and this row is the question of whether it should stay — raised now because `type_text` works, so a person or an agent really can be typing in a page field. It needs a way to know a page's editable element has focus and **the engine kit exposes none**, so the honest direction is a script-injected flag or CDP, plus a live measurement of today's behaviour before any decision. **Not claimed as a bug**: unverified in a live page. | `HANDOVER.md` §4.J | M |

**Then S27 landed — `type_text` types, and the six hypotheses are explained rather than merely exhausted.**
It had been the queue's oldest open row: the verb reported *"Typed N characters"* while the page observed no key
event at all. The fault was not the event's **contents** — six hypotheses about those were eliminated live, the
last being the platform key code, with our construction matching the kit's own working path field for field — it
was the **route**. CEF's `SendKeyEvent` does not reach this **windowed** renderer; the same keystroke delivered
as an `NSEvent` through the window's own `sendEvent(_:)` — the path a real keystroke from the window server takes
— types. Measured on a scratch instance through the agent surface, with the app's own `click` and its own keys,
the fixture reported `value=hello` and the full trusted sequence (`keydown → keypress → beforeinput → input →
keyup`) on its `text-field` (`HANDOVER.md` §4.N quotes it verbatim). So the row is deleted, its ledger —
`ToolCatalog.unimplemented` — is **empty**, and the surface serves **22 of 22** declared tools. The platform key
code is required by this route (an `NSEvent` has no DOM code) and the now-dead DOM key code was deleted with it;
the event construction is unit-tested (`CefEngineTests`). One imperfection the same measurement exposed was
found and then fixed in the same session: the key-up carried no character, so the page reported `keyup
key=Unidentified` where a real browser reports the key. It now carries the character it released, and the page
reports `keyup key=h` with the whole five-phase sequence trusted.

**S16 and S18 landed together** (Wave 2's tail), and both deleted a ledger row rather than adding one:
**S16** shipped `title_changed` and `download_started`, the last two events §5 deferred — each reachable through
the seam the rest of the vocabulary uses (CEF's `didChangeTitle`; the kit's download handler), so the deferral's
own rule (*ship each with its surface*) let them land instead of standing as a `not yet` that had gone stale.
**S18** closed **SR-4**, the register's last open finding: the console-report matching now requires the
**delivering tab** as well as the nonce, and it moved above the CEF boundary (`EngineBridge/ConsoleReportRelay.swift`)
so a test target without CEF can hold it — which was the whole reason the row waited. The register's "no test
target" note was accurate about the code and wrong about the conclusion; saying so was part of the fix.

### P3 — features (each is a milestone, not an increment)

| # | Slice | Ledger row | Size |
|---|---|---|---|
| S19 | **Archive view** (`cmd.viewArchive`) and `cmd.clearArchive`. Archive is *stored* and has no view — a surface that is one closure away. | 2 commands | M |
| S20 | **Library view** (`cmd.openLibrary`). Documents and easels exist as item kinds; nothing lists them. | 1 command + `newNote` | M |
| S21 | **Space management**: `renameSpace`, `manageSpaces`, `editSpaceTheme`. Spaces exist; nothing edits them. | 3 commands | M |
| S22 | **Profiles UI**: `changeProfile`, `newProfile`. The model has profiles; the surface does not. | 2 commands | M |
| S23 | **Permission prompts.** `EnginePermissionDecision` is plumbed and the controller answers `.prompt` with a note; the prompt is the missing half. | README "permission prompts" | M |
| S24 | **Boosts.** No `Boost` type exists at all — this starts at the model, not the UI. | 3 commands | L |
| S25 | **Multi-window.** The model already carries `windows` plural; the composition root and the chrome assume one. | 4 commands + README "multi-window" | L |
| S26 | **Import from another browser**, `newFolder`/`collapseAllFolders`/`expandAllFolders` (folders are not a concept yet), `newEasel`. Grouped because each is small *once its concept exists*. | 6 commands | M |

### P4 — blocked, and standing

- **Blocked by the kit, not by us:** `cmd.print` (no print API), screenshots, and the audio *indicator*.
  Recorded so nobody re-plans them from scratch.
- **Standing obligations, not slices:** the **human** security review
  ([`SECURITY-REVIEW.md`](SECURITY-REVIEW.md)); signing ([`SIGNING.md`](SIGNING.md)); the CEF rebase
  cadence ([`ARCHITECTURE.md`](ARCHITECTURE.md) §1). These never "land".
- **Tier 3 (remote transport)** stays deferred by locked decision 3, not by omission.

---

## How it is enforced

`./scripts/check.sh` — one command: the engine-seam check, the build, and the tests. That is the gate for
every slice above, run by whoever commits.

**Not now: CI.** This is still a proof of concept, so the gate is a command a person runs rather than a
pipeline that runs itself. The tradeoff is real and understood — the gate is only as good as the person
running it — and a CI job is one file whenever it starts being worth the ceremony. It is deliberately
*not* a slice in the queue above, which is product work.
