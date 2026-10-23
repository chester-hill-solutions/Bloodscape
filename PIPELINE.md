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
| Commands in the catalogue | 68 | `Sources/BaseKit/CommandCatalog.swift` |
| …implemented in the controller | 33 | the `perform(_:)` switch |
| …**advertised and not built** | **34** | `CommandCatalog.unimplemented` |
| …of those, **advertising a shortcut they cannot honour** | **3** | `CommandRegistryTests.testShortcutBearingUnimplementedCommandsAreKnownByName` |
| README "not built yet" | find-in-page · multi-window · permission prompts · `wait_for_selector`/`wait_for_load_state` · 3 deferred events | `README.md` |
| `AGENT-SURFACE.md` §10, still open | step 5 (a11y tree + `click`/`type_text`) · step 6 (distilled DOM) · step 8 (tier 3, deferred by decision) | §10 |
| Open review items | SR-4, SR-9 | `SECURITY-REVIEW.md` |

The dead shortcuts, by name, because a count is the least interesting thing about a set:
`Find ⌘F` · `Find Next ⌘G` · `Find Previous ⇧⌘G`. The other three — `New Window ⌘N`, `Save Page As ⌘S`,
`Print ⌘P` — were released with S3, and the commands stayed, drawn disabled.

---

## What the engine can actually do

A slice is only schedulable if the kit can carry it. This is measured against the vendored
`CefSwift 0.1.0` in `.build/checkouts`, because the alternative — planning a feature and discovering the
API is absent at build time — is how a queue turns into a list of apologies.

| Capability | In the kit? | Consequence for the queue |
|---|---|---|
| Find in page | `CefBrowser.find(_:forward:matchCase:)` — **but no result callback** | Buildable as **search + jump**. *Not* buildable as "1 of 7 matches": the kit never reports the count. Say so in the UI rather than faking it. |
| Synthetic input | `sendKeyEvent(_:)` — takes `cef_key_event_t`; mouse events likewise | `click` / `type_text` are buildable, **but the seam needs its own CEF-free event type** (`EngineKeyEvent`), or CEF leaks above `EngineBridge` and the seam check fails. |
| Accessibility tree | `setAccessibilityEnabled(_:)` exists — **the handler that delivers the tree does not** | CEF's own AX tree is **unreachable**. §10 step 5's "accessibility tree" must be built **from the DOM** instead (an addressable element list, as the spike already did: 38 nodes, 18 clickable handles). |
| Audio **mute** | `CefBrowser.isAudioMuted` (get/set) | Mute is buildable today. |
| Audio **playing** | **Nothing.** `cef_audio_handler_t` exists in C but is not surfaced | **No audible indicator and no auto-mute.** The payload field was *removed* (S5) rather than reported as a permanent `false`. |
| Print | Nothing | ⌘P cannot be honoured. Release it (S3). |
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
Markdown form that already existed. The dead-shortcut set is down to find's three keys, which S4 takes.

Sizes: **T** = trivial (one commit, no new behaviour), **S** = small, **M** = medium, **L** = large.
Each slice names the ledger row it deletes.

### P0 — delete the lies (all cheap, all certain)

| # | Slice | Ledger row deleted | Size |
|---|---|---|---|
| S2 | **Tab selection ⌘1–⌘9.** ⌘1 is the first tab, ⌘9 the last (the macOS convention: ⌘9 is *last*, not ninth). | new | S |
| S4 | **Find in page.** `cmd.find` / `findNext` / `findPrevious` over `CefBrowser.find`, plus a find bar. **No match count** — the kit cannot report one, so the bar says "Next" and never "2 of 7". | 3 dead shortcuts + README "find-in-page" | M |
| S6 | **Tab audio: mute.** `EngineTab.isMuted`/`setMuted` with defaults, CEF wiring, a `cmd.muteTab` toggle, and a context-menu row. The mute *state* is honest; the *audible indicator* is not buildable (see the table). | new | S |
| S8 | **`cmd.clearUnpinnedTabs`.** A new undoable edit — "tidy" must be reversible, and undo already reaches this shape. | 1 command | S |
| S9 | **`cmd.essentialKeyboardShortcuts`.** A cheat-sheet overlay built **from `CommandCatalog`**, so it cannot drift from the real bindings and cannot advertise a key that does nothing (which is the trap S1–S3 are clearing). This is M6's "shortcuts education". | 1 command | S |
| S10 | **`cmd.revealCurrentTab`.** Scroll the sidebar to the active row. | 1 command | S |
| S11 | **`cmd.toggleToolbar`** — show/hide the omnibox bar, as `toggleSidebar` does for the sidebar. | 1 command | S |

### P1 — the read family (the product's point)

| # | Slice | Ledger row | Size |
|---|---|---|---|
| S12 | **`get_distilled_dom`** (§10 step 6). Second script on the console channel `get_page_text` already proved: title, lang, headings, links, bounded node count. | §10 step 6 | M |
| S13 | **Addressable element handles** (§10 step 5, adapted). A DOM-derived element list with *stable* handles across calls — the hard part is stability, and it is the part to design first. | §10 step 5 | L |
| S14 | **`click` / `type_text`** over those handles. Needs the CEF-free input event type the table calls for. | §10 step 5 | L |
| S15 | **`wait_for_selector` / `wait_for_load_state`.** Falls out of S13 for free; the load-state vocabulary does not. | README "not built yet" | S |

### P2 — the agent surface's leftovers

| # | Slice | Ledger row | Size |
|---|---|---|---|
| S16 | **`title_changed`** and **`download_started`.** §5 defers them to "the surface that gives them meaning"; ship each with that argument written down, or keep deferring it with the argument written down. | 2 deferred events | S |
| S17 | **`agent_action_completed`** and the `agent_cursor` (§8) — lands with S14, which is what gives it meaning. | 1 deferred event | M |
| S18 | **SR-4** — the page-read relay matches by nonce alone. Needs the matching moved somewhere testable, which is why it waits. | SR-4 | S |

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
