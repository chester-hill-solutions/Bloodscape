# Asset prompt — CrabScape UI kit (cursors, glyphs, spot art, icon variants)

Use case: production UI assets for a native macOS app. **Not** a mockup, not a screen design.
Write the output of each run to its own file; one asset per image.

Why this file exists rather than a "design our UI" prompt: the browser's chrome is AppKit/SwiftUI and is
scored on contrast, target size, dark mode and 2× fidelity. Bitmap chrome loses all four, and the app
already uses SF Symbols throughout. What is genuinely missing is *art*: a cursor that says "the agent is
acting", a spot illustration for a panel with nothing in it, and small glyphs that survive 9 pt.

---

## MASTER PROMPT (paste this, then one ASSET line)

You are producing a single production UI asset for **CrabScape**, a native macOS browser built for
human–agent cooperation. The application itself is real AppKit/SwiftUI. **You are not designing a
screen, a window, or a mockup.** Do not draw window chrome, title bars, traffic lights, toolbars,
buttons, menus, panels, text, or device frames. Produce only the standalone asset described under
ASSET, floating on a fully transparent canvas.

**Art direction.** Quiet contemporary macOS: flat vector geometry, precise, calm, slightly tactile.
Maximum two tones per shape plus one accent. Think SF Symbols' discipline — round caps and joins,
uniform stroke, optical centring — not a parallel icon language.

**Palette (use only these, sampled, never invented).**
- ink `#1D1D1F`
- secondary `#4D4D4D`
- action blue `#0054B3`
- error `#A6001A`
- coral agent accent: sample it from the existing app icon (`output/imagegen/crab-navigator-icon.png`);
  do not introduce a second coral
- white `#FFFFFF` for knockouts

No purple. No gradients. No glow. No drop shadows. No bevels, gloss, 3D, or perspective.

**Legibility contract.** The asset will be rendered at 1× and 2× on light *and* dark macOS chrome.
Anything below 1.5 px effective stroke disappears; anything that depends on fine internal detail fails
below 16 px. Draw for the smallest size you will ship, then scale up, not the reverse. Silhouette must
survive being reduced to a solid black shape.

**Deliverable.** One PNG, 1024×1024, RGBA with genuine transparency, asset optically centred with a 12%
safe margin, no text, no watermark, no multiple variants in one image. Clean edges suitable for
downscaling with a Lanczos filter.

## ASSET — pick exactly one

**A. Agent-action cursor (pointer).**
A macOS arrow cursor, 32×32 pt canvas, tip at the top-left, arrow drawn at the angle and proportions of
the system arrow so it reads as a cursor and not as an icon. Coral fill, 1.5 pt white knockout follow,
then a 1 pt ink outline so it holds on both light and dark pages. Add one small solid coral dot (4 pt)
in the lower-right of the arrow, suggesting "an agent is holding this". No ring, no pulse, no sweep.

**B. Agent-action cursor (activating).**
Same silhouette and hotspot as A, but the arrow is white with a 1 pt ink outline and the coral accent is
a 5 pt hollow ring behind the tip, offset 2 pt up-left, clipped where the arrow overlaps it. This is the
"click in progress" state; it must read as the same cursor as A, not a different one.

**C. Pane-drag cursor.**
A 24×24 pt glyph: two rounded rectangles side by side, 1.5 pt stroke, the left one filled with 8% ink,
separated by a 3 pt gap, with a 6-dot grip (2×3, 1.5 pt radius) centred in the gap. Ink stroke, action
blue only for the grip dots. Reads at 16 pt.

**D. Empty-state spot illustration.**
A 240×160 pt scene, no frame, no background plate: a thin-stroke open panel outline (ink 1.5 pt, 8 pt
radius, one corner left open) with a small coral crab claw resting on its lower edge and three short
action-blue motion ticks above it. Warm, quiet, obviously not an error state. Two tones plus one accent.
Must still read as "nothing here yet, and that's fine" at 120×80.

**E. Status glyphs (one image, 2×2 grid, each cell 256 px).**
Four 16 pt optical glyphs on a 32 px grid, uniform 2 px stroke, round caps: (1) allowed — check;
(2) denied — minus in a circle; (3) failed — exclamation in a triangle; (4) waiting — clock. Ink only;
no colour, no fills, no badges. These must sit beside 11 pt text without looking heavier than it.

**F. App-icon alternate ("agent working").**
Square 1024×1024, full-bleed to the macOS icon grid (824 px rounded square, 185 px radius, 100 px
margin), same coral crab + petrol-teal globe as the shipped icon, adding one small teal activity dot in
the upper-right corner of the tile. No letters, no "N", no glossy highlight, no inner shadow.

## NEGATIVE PROMPT

text, letters, numbers, words, logos, watermarks, signature; window chrome, title bar, traffic lights,
toolbar, sidebar, menu bar, buttons, panels, tabs, scrollbars; device frame, laptop, monitor, desk,
wallpaper; mockup, screenshot, presentation, wireframe, annotations, arrows pointing at things;
gradient, glow, bloom, drop shadow, soft shadow, bevel, emboss, glass, gloss, reflection, 3D, isometric,
perspective; skeuomorphism, cartoon, mascot, emoji; purple, magenta, neon; multiple variants in one
image; background, checkerboard, matte; blurry edges, JPEG artefacts.

## What actually happens when you run this (measured, 11 generations, $1.96)

Three failures cost four re-rolls. Fix them in the prompt, not in Photoshop:

1. **Never write "transparent canvas".** Gemini 3 Pro Image reads it as "draw a transparency checkerboard"
   and paints one into the PNG. Two assets came back with a baked-in checker pattern. Say instead: *"the
   asset alone on a flat opaque background"*, and name the key colour: *"one single flat uniform colour,
   pure magenta #FF00FF, edge to edge — not a checkerboard, not a transparency grid, not a pattern."*
2. **Say "NO fill" and mean it.** For outlined shapes the model fills them anyway (a purple rectangle
   where the palette has no purple; a blue rectangle where the brief asked for outline only). Repeat
   "interiors show the background colour through" per shape.
3. **Opacity is not a thing it can do.** Key the magenta out with a hard threshold; a soft threshold
   leaves a haze over half the canvas. Then check the asset on **dark** chrome: black-only strokes
   disappear. Either generate with a white knockout under the ink (cursors) or add one programmatically
   (dilate the alpha mask and composite white beneath).

Also: an image-to-image edit beats a re-roll when a state must match an existing one. The activating
cursor only matched the idle cursor after the idle PNG was passed back in with "keep the silhouette
exactly, change only the body colour".

## Export contract

| Asset | Canvas | Also required | Hotspot / notes |
|---|---|---|---|
| A, B cursors | 32 pt (64 px @2×) | 1× and 2× PNG, true alpha | hotspot at arrow tip; ±1 pt tolerance |
| C pane-drag | 24 pt (48 px @2×) | 1× and 2× PNG | hotspot at glyph centre |
| D spot art | 240×160 pt (480×320 px @2×) | light + dark renders | transparent, no plate |
| E glyphs | 4 × 256 px cells | export each at 32 px and 64 px | optical, not metric, centring |
| F icon | 1024 px | `Crab.iconset` sizes 16–1024 | no alpha on the rounded tile |

Convert to `.icns` with the repo's existing pipeline:
`iconutil -c icns output/imagegen/Crab.iconset -o output/imagegen/crab-navigator.icns`.

## Review gate before any asset ships

1. Downscale to its smallest real size; if the silhouette is unclear, regenerate — do not "fix in code".
2. Render on `#F2F2F2` and `#1C1C1E`; the asset must hold in both without a variant.
3. Compare stroke weight against a neighbouring SF Symbol at the same point size; heavier or lighter is
   a rejection.
4. Confirm no letterforms anywhere in the image (models invent them inside small shapes).
5. Cursors only: confirm the hotspot still lands on the tip after downscale, by overlaying at 2×.
