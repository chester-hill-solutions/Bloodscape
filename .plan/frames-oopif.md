# S10 measurement — cross-origin OOPIF on the pinned CEF

Date: 2026-10-29. Runtime: the pinned CEF in `Vendor/CefSwift` (`Chromium 148.0.7778.218`), debug
bundle `dist/CrabScape-Frames.app`, scratch support directory.

## Fixture

- Top document: `http://127.0.0.1:8899/index.html`.
- Same-origin iframe: `/child.html?which=same`.
- Cross-origin iframe: `http://localhost:8899/child.html?which=cross` (same server, different host,
  therefore a different origin).
- Each child has a heading, a `#frameField` text input, a `#frameButton` button and a listener that
  writes `frame button clicked` into the child DOM.

## Result: pass

`list_frames` returned three frames:

```json
[
  { "id": "9-8C70…", "parent_frame_id": "8-97C3…", "name": "cross",
    "url": "http://localhost:8899/child.html?which=cross",
    "is_main": false, "is_same_origin_as_top": false },
  { "id": "8-97C3…", "parent_frame_id": null, "name": "",
    "url": "http://127.0.0.1:8899/index.html",
    "is_main": true, "is_same_origin_as_top": true },
  { "id": "8-01F1…", "parent_frame_id": "8-97C3…", "name": "same",
    "url": "http://127.0.0.1:8899/child.html?which=same",
    "is_main": false, "is_same_origin_as_top": true }
]
```

- `get_page_text` with the cross-origin `frame_id` returned `Child document / cross`; the top read
  still returned the top document.
- `get_field` with the cross-origin id returned `frame value` (11 bytes); `set_field` returned
  `verified: true` and `events: ["input","change"]`; the read-back was `changed`.
- `get_element_handles` with the cross-origin id returned the child's textbox and button with
  `eh_…` handles.
- `click` on the child button was delivered at the translated top-viewport point and the child
  listener wrote `frame button clicked`, read back through `get_page_text(frame_id:)`.

So, on this pinned CEF, a cross-origin OOPIF **is** in `get_frame_identifiers`, is script-reachable,
and its handles can be acted on. `AGENT-SURFACE.md` advertises that measured result.

## Limits recorded rather than hidden

- The offset resolver matches the child frame to its parent's `iframe`/`frame` element by `name` or
  `src`. A frame with neither, or a parent document that cannot be addressed, yields "offset
  unavailable" rather than a guessed click point.
- Frame `click_at` coordinates and frame screenshots remain deferred: their points/pixels would need
  the same offset plus a frame-local capture, and the top-document capture is the documented verb.
- The frame tree is read from CEF at the moment of the call. A navigation replaces ids; an id from
  before the navigation is `noSuchFrame`.
