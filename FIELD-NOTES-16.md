# FIELD NOTES 16 — Trusted clicks land in empty space, and the surface says they worked

Session: 2026-11-08. Driving five consumer contest entry forms end to end: a Wooobox embed
inside a retail product page, a Gleam campaign, and a pre-rendered form served from S3 and
embedded by a magazine. Nothing here is a site problem. Every finding is the browser surface
reporting success for work it did not do, or withholding the one detail that would have made
the next call correct.

Nothing was destroyed and one entry did complete. But the gap between "the tool returned 200"
and "the page changed" was wide enough to hide a broken input path for most of the session, and
that gap is the subject of this note.

## 1. `click` dispatches at a document coordinate and never scrolls the target into view

The catalogue says to prefer `click` by handle over `click_at` because coordinates go stale.
It does not say that the handle is resolved to a **document** coordinate and dispatched there,
whether or not that point is on screen.

```
viewport: 713 tall
click submit (Wooobox frame)   → "verified none", x 97.5   y 1018.3
click submit (ELLE frame)      → "verified none", x 587.5  y 2106.2
```

Both targets were real, both reported a `role` and a `handle`, both were returned as
`in_viewport: true` by `get_element_handles` a moment earlier. Both did nothing, because the
dispatch point was 300–1400 px below the bottom of the viewport. There is no error, no
warning, and no diff — `verified none · 0 added, 0 removed` reads exactly like a click that
landed on a non-interactive pixel.

A caller cannot distinguish these three states from the result:

- the click landed and the page ignored it,
- the click landed somewhere else entirely,
- the click was dispatched into empty space below the document.

Every one of them returns the same shape. The re-entry page for the S3 form was submitted four
times with four plausible-looking click results before I understood that none of them had
reached the button.

The control case matters: the same verb, on the same build, **works** when the number is right.
A click on a Gleam accordion header at `y 483.5` in a 676 px viewport returned
`verified dom · 2 added, 1 removed` and changed the page. So the click path is sound; it is the
coordinate it is handed that is wrong.

**Ask:** scroll the element into view before dispatching, or refuse the call with the reason —
`target at y=2106 is outside the 713 px viewport; scroll or use …` — the way `screenshot`
already refuses a tab with no pixels rather than answering with a blank image. A silent no-op
is the one outcome that must not be available.

## 2. Frame-local and document coordinates are reported side by side with no label

`get_element_handles` on a cross-origin frame reports a box relative to **that frame's**
viewport. `click` on the same handle composes the frame offset and dispatches in the **top
document**. Same element, one call apart:

```
get_element_handles frame_id=…  → { y: 392.19, in_viewport: true }
click              handle=…     → { y: 2106.25 }
```

Two coordinate spaces, no marker on either, and the one a caller is told to trust
(`in_viewport`) is the one that describes the frame rather than the screen. The 392 is correct
for the frame and meaningless for the click; the 2106 is correct for the click and contradicts
the `in_viewport: true` I had just read.

This is FIELD NOTES 15 §2's lesson one level out: the tool is right and the model of it is
wrong, and the documentation that would have fixed the model is missing.

**Ask:** say which space each number is in, and make `in_viewport` mean the screen, not the
frame — or return `frame_in_viewport` and `document_in_viewport` separately.

## 3. `scroll` reports success without scrolling, and nothing measures where you ended up
Three calls of `scroll delta_y=800` against the magazine page left the contest iframe at the
same document `y` (1784.4) and still `in_viewport: false`. `press_key … key=PageDown` on a
focused field three times returned `verified none` and moved nothing. Neither verb returns a
resulting `scrollY`, and no read tool exposes one, so a caller has no way to tell "scrolled
600 px" from "did not scroll" — every click after a scroll is a guess dressed as a fact.

```
scroll delta_y=800  → { "delta_y": 800, "tab_id": "…" }   ×3
get_element_handles selector="iframe" → y 1784.41, in_viewport false   (unchanged)
```

It is not that `scroll` is broken. On the Gleam page the same call moved a link from `y 894`
to `y 463` and flipped `in_viewport` to `true`, and the click that followed landed. On the
magazine page — a long article with the form in an iframe — two thousand pixels of scrolling
across four calls moved nothing, which reads identically: `{ "delta_y": 500 }`, no error. The
difference is which scroller the page uses, and nothing in the result says which one was
addressed.

The owner's remedy, once I was told it, is to **cycle the pane width** — `contain → 1024 → 1280
→ 1440`, `PaneWidthMode.next` in `BaseKit/Window.swift`. It works, and it is why the Gleam click
above landed: `contain` reflows the campaign page into its narrow layout, moves the entry row
from `y 894` to `y 489` inside a 676 px viewport, and the click coordinate that follows is
correct.

It is a good workaround and it belongs in the catalogue, but it is worth being precise about
what it fixes: **reachability on pages short enough that a narrower layout pulls the target
up**. It does not fix a long page whose target sits in an iframe, and a caller cannot tell which
kind of page it is holding until it has already tried all four widths.

```
magazine contest iframe, document y by width mode:
  contain → iframe not among the first 2,500 px of nodes
  1024    → 1754        1280 → 1784        1440 → 1831      viewport height: 676
```

Four modes, four layouts, and the submit never came within a thousand pixels of the viewport.
Width cycling is the right instinct and the wrong instrument for that shape — which is an
argument for `scroll_into_view(handle)` rather than for more width presets.

**Ask:** return the resulting scroll position, and add `scroll_into_view(handle)` — the
primitive every caller is trying to build out of `scroll`, width cycling and arithmetic. Note
the page-level trap too: `scroll` has to scroll the *right* scroller. Here the outer document
scrolls and the iframe does not, and nothing in the result says which one was addressed.

## 4. A checkbox cannot be clicked, and `set_field`'s boolean form is undocumented

The ELLE consent box is a plain `<input type="checkbox" required>` wrapped in a `<label>`. Two
trusted clicks returned `click_count: 1` with `checked: false` afterwards:

```
click handle=eh_…_6            → checked false
click handle=eh_…_6   (again)  → checked false
set_field value="GPB"          → refused: "checkbox and radio values must be true or false"
set_field value="true"         → verified true, checked true
```

The double-toggle of click-on-input-inside-label is the likely cause, but the surface neither
says so nor offers the alternative — I found `value="true"` by reading an error message, not
documentation. On the Wooobox form the checkbox is styled and does not appear in the
addressable list at all, so click-by-handle was never on the table there either; `set_field
selector="#custom_5_id" value="true"` was the only path.

**Ask:** document the boolean form of `set_field` for checkboxes and radios, and add
`check(handle, checked: bool)` — writing a boolean state by passing a string to a text-field
verb is a shape that invites exactly this guessing.

## 5. Blur-driven validation is unreachable, and the alert that would have diagnosed it is swallowed

`set_field` dispatches `input` and `change` once each. Plenty of forms validate on `blur`
instead. This one does:

```js
input.addEventListener("blur", …)                 // sets validity for the postal-code field
boutonSubmit.addEventListener("click", e => {     // blocks submit when invalid
  if (invalide) { e.preventDefault(); alert("… code postal est invalide …"); }
});
```

`etatsValidite` is initialised `false` and only ever set by `blur`, so a field written purely
through `set_field` can never become valid. There is no `blur` verb, and `press_key … key=Tab`
moves focus without giving a caller any way to confirm the handler ran. The guard then fires an
`alert()` — and `get_dialog` reported `dialog: null` on every attempt. Whether the alert was
auto-dismissed or never raised, the only diagnostic the page offered was invisible to the
surface.

**Ask:** a `blur` verb, or `set_field(…, commit: true)` that dispatches `blur` after `change`;
and if page dialogs are auto-dismissed, say so in the result rather than reporting a clean read.

## 6. `screenshot` has no `output=file`, so one screenshot costs a megabyte of context

`grep_page` has `output=file` and says so. `screenshot` does not, and it returns the PNG as
base64 in the tool result. I called it once to see a form and got roughly a megabyte of
base64 — twice, because the first time I did not believe the output. In a session that is
otherwise dominated by 200-byte JSON results, that is the largest single context hazard on the
surface, and it is the verb an agent reaches for first when text is not enough.

**Ask:** `output=file` for `screenshot`, returning `path` and `bytes`, matching `grep_page`.
Until then the catalogue should warn: *"returns the image inline as base64; prefer
`element_at_point` and `get_dom_outline` when you only need to know what is there."*

## 7. Argument names vary per verb, and `crab tools` will not tell you

Four round trips, all avoidable:

```
crab exec press_key … selector=#zip key=Enter   → "Missing required argument handle."
crab exec set_zoom … zoom=0.3                   → "Missing required argument level."
crab exec press_key … key=" "                   → "Missing required argument key."
crab exec press_key … key=Space                 → "key has an unsupported value: Space"
```

`press_key` takes `handle` and refuses `selector`, while `set_field`, `select_option` and
`get_field` all take `selector`. Space has no spelling that works, so a checkbox cannot be
activated by keyboard either. `crab tools` prints descriptions but no parameter lists; `crab
exec <tool>` prints usage only after you have already failed.

**Ask:** `crab tools --json` with input schemas, or `crab help <tool>`. And one spelling of
Space (`Space` *and* `" "`), since keyboard activation of checkboxes is otherwise closed off.

## 8. Two bundles, one bundle id: you cannot switch by opening the other one

FIELD NOTES 15 §4 recorded that `dist/CrabScape.app` does not exist in a source tree and that
`-W1`, `-Capacity` and `-HillClimb` share a bundle id. The consequence for a person debugging:
`open dist/CrabScape-W1.app` while HillClimb is running **just activates the running app**. No
error, no second instance, no switch. To actually move builds you have to terminate the running
`CrabApp` first.

Both shipped bundles also advertise **58 tools against a CLI that expects 60** — the warning
is correct and applies to every bundle on disk, not to the one I happened to launch first.

**Ask:** `crab status` should name the bundle path it is running (15 §4 already asked for
this) and, when the tool-count mismatch appears, say that no bundle on disk satisfies it.

## 9. After a relaunch, a live campaign page came back as a Cloudflare challenge

Not a defect, but it changed the shape of the task and nothing on the surface anticipated it.
The Gleam tab restored, then read as:

```
One more step
Please complete this security check to access gleam.io
IP: … Ray ID: …
```

with zero addressable elements. There is no "the page is an interstitial, not the content" read
— it is a page with no handles, which is also what a loading page and a broken page look like.

**Ask:** `get_page_text` already shows the text, so this is a catalogue note rather than a
feature: when `get_element_handles` returns empty and the text names a challenge, the caller
should be told the difference between *nothing to act on* and *nothing loaded yet*.

## 10. What did work, and what that says about where the fault is

The one entry that completed was submitted with no trusted click at all:

```
get_element_handles frame_id=…      → tab order, submit handle, box{y:434}
set_field ×4, set_field(value="true"), select_option
press_key handle=<postal> key=Tab   ×3    (Tab order: 1+1, checkbox, submit)
press_key handle=<postal> key=Enter       (submit input, implicit activation)
→ frame navigates, reads back "You have 1 entry"
```

DOM writes, keyboard, re-read, confirm. That is the whole surface working as designed, against
a form in a cross-origin iframe, on a page whose contest widget never rendered its own text
into the parent document.

So the fault is narrow and specific: **the mouse path**. `click` and `click_at` are the two
verbs that report success without evidence, and they are the two an agent reaches for first,
because the catalogue tells it to.

## 11. Unresolved: there is no way to see a failed request

One form never submitted and I could not close the case. Everything was filled, the button was
`type="submit"`, and four different activation paths — trusted click, `Enter` on the button,
`Enter` in a text field (implicit submission), `Tab` to the button then `Enter` — produced no
navigation, no DOM change, no dialog and no error. Its submit handler is a third-party script
that posts the form to a marketing subdomain rather than letting the browser navigate.

Two explanations fit, and the surface cannot tell them apart:

- the click never landed (§1), so no handler ever ran;
- the handler ran and its cross-origin POST was refused — this profile has
  `blocksAdsAndTrackers: true`, and the POST target is exactly the kind of marketing domain a
  tracker list eats.

`get_dialog` is clean, so nothing raised an alert. There is no network read, no console read,
and no way to ask "did this page issue a request, and did it fail". That is the mirror image of
§1: the surface reports *no change*, which is true and useless.

**Ask:** a bounded network read — the last N requests for a tab with method, status, and
whether the browser blocked them — or at minimum a per-tab blocked-request count. A caller
driving a form does not need payloads; it needs to know whether the page's own submission was
attempted and whether the browser stopped it.

## What this asks of the browser

- Scroll the target into view before dispatching a click, or refuse with the coordinate and
  the viewport height. Never return success for a dispatch outside the viewport.
- Label coordinate spaces. `in_viewport` should mean the screen, or be split into frame and
  document variants.
- `scroll_into_view(handle)`; return the resulting scroll position from `scroll`; and say in
  the catalogue that cycling the pane width (`contain → 1024 → 1280 → 1440`) is the reliable way
  to bring a below-fold target on a short page into range.
- `check(handle, checked)` and a documented boolean form of `set_field`.
- A `blur` verb, or `commit` on `set_field`, for forms that validate on blur.
- `output=file` on `screenshot`, and a warning in the catalogue about inline base64.
- `crab tools --json` with schemas, so argument names are discoverable before the first
  failure. One spelling of Space.
- `status` to name the running bundle, and to say when no bundle on disk matches the CLI.
- Distinguish *no addressable elements because the page is an interstitial* from *because it
  has not loaded*.
- A bounded network read, or a per-tab blocked-request count, so "the page did nothing" can be
  told apart from "the browser stopped the page from doing it".
