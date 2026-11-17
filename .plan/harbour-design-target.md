# Harbour — approved product design target

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Approved design specification. Scheduling and implementation status are maintained in the canonical plan; the saved mockup is not browser acceptance.

**Approved:** 2026-11-11, by the user: “This is our goal, put it in the plans.”\
**Status:** approved design direction; the Harbour shell is implemented on
`main` (rail, context sidebar, chat/agent panel, settings, profiles), with
space/folder organization and adaptive layouts still open. The 2026-11-18
glassy/saccharine direction below governs the next material pass.\
**Implementation priority, 2026-11-14:** the user directed Rust, Rune and redesign implementation to proceed now. The [basic-browser checklist](basic-browser-validation.md) remains cutover/release acceptance, not a start prerequisite. Follow the canonical plan for the first Rune/Harbour page and technical dependencies; no gate pass is claimed.

## Direction update — 2026-11-18: glassy / saccharine

The user's note: the current build reads a bit too "OpenCode" (flat, matte,
developer-tool chrome), and wants **"a bit of that glassy/saccharine look back
into it — gumdrops and thin rubbery translucency."**

This supersedes the earlier anti-gloss and small-radius guidance **for chrome
surfaces only**. It does not reintroduce the rejected heavy bevels, oversized
controls or glass over page content.

- **Thin glass, not frosting.** Rail, context sidebar, chat header/composer,
  settings, profile surfaces, selected-tab fills and the approval sheet use a
  low-opacity tinted fill over a softly blurred, colour-washed backdrop: blur
  ~14–20 pt, tint alpha ~0.55–0.75, a 1 px inner top highlight and a thin outer
  edge. Page content stays opaque.
- **Gumdrop geometry.** Chrome corners move to 10–12 pt for controls/rows,
  14–16 pt for cards and composer; small status chips may be pills. Not every
  element becomes a pill, and hit targets do not grow beyond the compact
  desktop sizing.
- **Rubbery feel.** Press settles with a 0.97–0.98 scale and a short spring
  release; hover lifts ~1 pt and warms the rim. No constant animation, no
  glossy stripe, no keycap pedestal.
- **Saccharine accents.** Coral, peach, mint and blueberry appear as small
  gradient/tint moments on selection, primary actions and status chips. Blue
  remains the primary action/selection identity. Colour is not spread across
  body text or the page.
- **Readability first.** Body and small labels keep 4.5:1 contrast on glass;
  reduce-transparency and reduce-motion preferences flatten blur and motion.
  Light mode gets the same material with lighter tints.

## Reference and authority

The selected reference is the **single dark browsing-and-chat page with the claw Snip tool and the Crab logo below the window controls**:

- [Open the saved mockup](design/harbour/approved-dark.html).
- [Editable mockup source](design/harbour/approved-dark.fragment.html).
- [Snip claw icon](design/harbour/snip-crab-claw.png). The Crab brand mark is embedded in the mockup and comes from the existing app icon.

These files are stored in the repository; the goal does not depend on the chat's visualization directory. The standalone preview contains the same selected design, wrapped for browser viewing; preview icons may require the bundled preview runtime's network resources.

This target supersedes earlier single-sidebar diagrams and the earlier broad screen gallery **for visual direction**. Their feature inventories and behavioral contracts still apply. The heavily beveled Neo-Aqua treatment and oversized glass pills are superseded. During further design iteration, show **one page at a time** unless the user asks for broader coverage.

The HTML is an interactive design mockup with fictional venue content and simulated agent delivery. It is not evidence of shipped browser behavior. Its Snip preview crops a cloned DOM surface; production Snip must capture actual rendered page pixels.

## Component kit page

The shell now carries an in-app component lab at `rust/crab-app/src/components.rs`.
Open it with `--components`, `CRAB_RUST_COMPONENTS=1`, or Settings → About →
Component kit. It is a full-window gallery, not a product destination:

- foundations (palette, type scale, glass samples);
- buttons (variants, sizes, disabled/pending);
- inputs, search, text area;
- selection, status badges, rail/nav rows;
- sidebar rows, toolbar, page sections, empty states;
- agent chat header, activity, approval sheet and composer.

### 2026-11-17 adaptive context sidebar

The reference widths (44 / 154 / flexible / 296) are now a budget rather than a
fixed layout: rail and agent column stay, and the contextual sidebar yields
before the page drops under 600 pt.

- `State::window_width` comes from the shell's own root `on_layout`, so the rule
  is about content width, not the OS frame.
- Collapse is automatic under 1,094 pt (44 + 154 + 296 + 600) and manual from a
  rail toggle; a surface that lives in the sidebar (settings, library, profile
  switcher) always reveals it.
- The agent panel stays docked for now; the 900–999 pt drawer and little-window
  sheets are still open.

### 2026-11-17 shell material pass (S3)

The accepted lab tokens are in the shell, kept quiet:

- **A near-neutral backdrop.** `wall_top` `#1c1c22` → `wall_bottom` `#17181c`,
  almost no hue. Page content stays opaque, so this only shows behind the
  chrome. A colourful violet→teal wash with blurred glows was tried first and
  rejected as too loud: the shell is not the lab, and the wall must not compete
  with page content.
- **Chrome is a light film, not a darker fill.** Rail and agent column paint
  white at 0.035, the context sidebar at 0.045, the toolbar `layer_01` at 0.72
  and cards `bg_base` at 0.62. A dark fill over a dark wall stays dark; a light
  film reads as a panel.
- **Gumdrop radii.** Kit tokens move from 2/4/6/8/10 to 3/6/10/14/18, so
  controls are 10 and cards are 14 without per-component overrides.
- **Glass hairlines.** `border_muted` is white at 0.10 rather than the solid
  `line` colour, so card and input edges catch light.
- **Candy is accent-only.** The grab, the Snip claw, selection blue and status
  dots carry colour; the background does not.

Evidence: `.cache/crab-rust/shell-material6.png` (shell) and
`.cache/crab-rust/kit-shot19.png` (lab after the radius change).

### 2026-11-17 correction: less fog, more candy

After the first full gallery the direction moved once more:

- **Dial the glass back.** Blur 14 (was 28), white tint 0.055→0.012, edge
  gradient 0.24→0.03, shadow 16/28 at 0.18. The cards read as thin tinted
  panels, not fog. Keep translucency on chrome only.
- **A bit more candy.** Backdrop blobs get more saturation and less blur (70–80)
  so colour survives the card material; coral/peach/mint/blueberry/violet stay
  as small accent moments, and the featured Candy control is the only full
  gradient button.
- **The grab is the logo's crab.** Not the line `icons::CRAB` glyph: the mark
  is the app icon artwork, baked into the app as `rust/crab-app/assets/crab-mark.png`
  (from `output/imagegen/Crab.iconset/icon_256x256.png`) and drawn with
  `El::pixels` through a once-decoded `rune::ImageCache` image. It is used in the
  rail, the lab header and the lab's Mark section at 16–56 px; the line glyph
  survives only as the pre-decode fallback. The grab is never an action.
- **The Snip claw is a pincer, not scissors.** Draw it as a filled pincer with a
  V notch and a short arm, so it cannot read as a lightbulb, pin or peace sign
  at 12–16 px. It labels the Snip action only.

### Capturing the lab

The page view is a real CEF child view, so any full-window Rune surface must park
it or it paints over the lab at its launch-time rect (`State::viewport` defaults
to 220,74 772×786). `components::park_native_page` moves every browser view
off-screen while the lab is open; the page slot's `on_layout` restores it.

Iteration loop:

```sh
python3 scripts/build-rust-app.py --profile dev --receipt .cache/crab-rust/kit-build.json
python3 scripts/package-rust-app.py --build-receipt .cache/crab-rust/kit-build.json \
  --output .cache/crab-rust/previews/CrabScape-Kit.app \
  --bundle-id com.chesterhillsolutions.crabscape.kit
```

Launch with `--components --disposable` (`--disposable` uses Chromium's mock
keychain, so a fresh unsigned build does not stop on the "Chromium Safe Storage"
keychain prompt). Raise the window with `NSRunningApplication.activate` and
capture with `screencapture -x -o -l<window id>`; `screencapture` alone misses
nothing but includes every other window.

Use this page to judge the glassy/saccharine direction with real Rune components.
It uses `backdrop_blur`, gradient tints, `border_gradient` and shadow; page
content remains opaque. Changes accepted here move into `ui`/`harbour` tokens
before the shell material pass.

## Selected layout

```text
+------+----------------+--------------------------------+--------------------+
| native window controls| Back / address / claw Snip     | Codex · Connected  |
|      |                +--------------------------------+                    |
| Crab | current space  |                                | page conversation  |
|      | tabs / context |         live page              |                    |
| rail |                |                                |                    |
|      |                |                                | capture attachment |
|      |                |                                | message composer   |
+------+----------------+--------------------------------+--------------------+
```

- **Outer rail:** compact browser-wide navigation. The Crab logo is a small brand anchor below the native close/minimize/full-screen area, never occupying its hit region.
- **Second sidebar:** the current space's tabs or the selected section's contents. Keep this separate from the rail; allow deliberate collapse and restoration.
- **Page:** gets the central workspace and a compact toolbar. Preserve existing pane, tab and omnibox behavior.
- **Agent chat:** remains visible on the right in the reference browsing layout. Do not simplify the design by removing chat. Preserve person-opened presentation and the no-ambush rule; this is not a requirement to auto-open chat on every launch or agent event.
- Use native window controls in the actual application. The colored circles in the mockup only indicate their reserved position.

Reference column widths are approximately **44 / 154 / flexible / 296 px**. They guide proportions, not untested production breakpoints. Validate logical-point sizing, page usability, text scaling and small-window adaptations in the Rune plan; do not force four columns into a Little Window.

## Visual language

| Element | Approved direction |
|---|---|
| Overall | Compact desktop chrome with a glassy/saccharine material: soft tinted translucency, gumdrop corners and rubbery press, with blue selection/action accents. Dark mode is the reference; light mode and accessibility preferences are retained. |
| Surfaces | Thin tinted glass over a colour-washed, softly blurred backdrop on chrome; page content stays opaque. Charcoal/graphite base in dark mode, lighter tints in light mode. Content readability and website styling are not compromised. |
| Blue | Clearly visible on the active rail item, selected tab and primary send/action control. Blue remains part of the identity; the rejected treatment was excessive bevel/shine and bulk, not the existence of blue. |
| Corners | Gumdrop chrome: 10–12 px for controls/rows, 14–16 px for cards and composer; pills only for small status chips. Avoid oversized pill controls and thick bevelled frames. |
| Spacing | Tight, consistent desktop spacing. Reference headers are about 42 px; compact navigation rows about 29–30 px; gaps mostly 4–12 px. Preserve readable type, keyboard access and adequate pointer/touch targets. |
| Buttons | Glassy and rubbery: low-opacity tinted fill, thin inner highlight/outer edge, short spring on press (0.97–0.98 scale). No thick keycap pedestal, harsh glossy stripe or exaggerated bounce. |
| Typography | Quiet system sans-serif, small stable author/status labels, clear content hierarchy. Do not create hierarchy by adding more badges, boxes or repeated headings. |
| Branding | Small existing Crab mark in the rail, with room above for native window controls. Keep branding restrained. |
| Status | Visible words such as Connected, Paused and Needs you, in one relevant home. Color may support the label. |

Retain the established constraints: uniform full outlines or straight dividers, no colored single-sided border wrapping rounded cards, no permanent status footer, no duplicate chat/composer, and no repeated connection/ownership instructions across multiple surfaces. Motion respects reduced-motion preferences. Compact mockup dimensions do not waive contrast, accessibility or native hit-target validation.

## Snip — selected new capability

**Entry point:** a tactile **Snip** button in the page toolbar, using a **crab claw/pincer icon**, not scissors. Keep the readable Snip label and an accessible action name.

Person journey:

1. Choose Snip on the intended page.
2. Select a rectangular region. Provide a keyboard-accessible alternative, represented by **Capture details** in the mockup, plus Escape/cancel.
3. Preview the captured region beside its captured page address and dimensions.
4. Retake, cancel, or **Attach to chat**. Capture/attachment alone sends nothing.
5. Show a compact removable thumbnail attachment in that page's composer. Opening it reveals the preview again.
6. Send the snip to the explicitly selected connected agent with the message. A snip may be sent without extra message text. Sending optional page text remains a separate choice.

Implementation requirements:

- Use the existing engine pixel-capture seam as the starting point: [`EngineTab.capturePNG`](../Sources/EngineBridge/EngineTab.swift). Prove the viewport/scale/crop path on real CEF pages, including canvas, frames and 1×/2× display scaling. Do not substitute DOM reconstruction, inferred text or an app-window screenshot that includes unrelated content.
- Bind capture, region, source address and attachment to the originating page session and document generation. Navigation, recipient changes, disconnects and stale async replies must not silently retarget or transmit a capture. Per-page drafts retain their own attachments.
- Sharing selected pixels does not share the live tab, grant page control or let the agent invoke Snip. Keep the existing person/agent authority boundary and no-ambush policy.
- Define bounded image sizes and the person-turn image-attachment delivery contract before implementing delivery. Existing screenshot bytes and a simulated mockup send do not establish that the current person-turn protocol carries images.
- Keep captures temporary by default. Private captures stay in memory. Any opt-in saved-conversation image storage needs an explicit bounded storage/lifetime design; audit metadata/digests rather than image bytes or captured text.
- Design idle, selecting, reviewing, attached, sending, failed and disconnected states. Cancel/remove preserve the rest of the draft; failures keep the attachment available for deliberate retry. Restore focus to the relevant capture or composer control.

## Planned slices and acceptance

These are active implementation slices, not completed work. Respect per-slice host/bridge/authority prerequisites, cutover acceptance and one-page iteration scope.

| ID | Slice | Depends on | Acceptance |
|---|---|---|---|
| HAR-1 | Theme and tactile control primitives | Pinned Rune host and approved one-page target | One page matches the reference in dark mode; neutral light mode remains usable; selected blue, small radii, pressed states, focus, contrast and reduced motion are verified. Reuse in Rune U1.3. |
| HAR-2 | Dual sidebar, window controls and page/chat composition | HAR-1; existing host/focus contracts | Rail, contextual list, central page and right chat match the target; native window hit regions remain clear; collapse/restore and resizing preserve live CEF views and drafts. Reuse U2.1–U2.3. |
| HAR-3 | Snip capture feasibility and attachment contract | Stable engine/agent seams; reviewed capture/attachment contract | Real page pixels, region/scale mapping, cancellation, page identity and bounded image delivery are proven and documented. No new public agent privilege is inferred. |
| HAR-4 | Claw selection, review and per-page attachment UI | HAR-2–HAR-3; Rune U3.2–U3.3 | Pointer and keyboard capture → preview → retake/cancel → attach/remove work on a real page, without sending or granting live control. |
| HAR-5 | Explicit agent delivery and failure handling | HAR-4; reviewed attachment contract | Correct page, recipient and captured image reach the agent only on Send; disconnect/navigation/private-mode/size failures preserve the draft and remain visible; no capture content leaks into logs. |
| HAR-6 | Broader screen rollout | One-page review accepted; relevant migration phases | Apply the approved primitives to the remaining major views, preserving behavior. Expand visual design exploration beyond one page only when requested. |

Snip is a new follow-on capability, not a claim of UI-port parity or a reason to mark Rune G0/G3 complete. The target is achieved only when the browser implements the approved composition/materials and the real capture-to-agent journey passes its acceptance checks.
