# Harbour feel standard (HAR-1)

The approved mockup is cleaner, tighter and has more feeling than the current
build. Those three words are the acceptance bar for HAR-1; this file turns them
into rules so a change can be judged rather than argued about.

## Cleaner

- One home per fact. Connection status lives in the chat header (`Codex ·
  Connected / Paused / Needs you`); no second copy in the sidebar, toolbar or a
  status footer.
- No permanent footer or status strip. Save state is shown only when it is not
  "saved", as a retry affordance.
- No repeated instruction text. A sentence explaining the same boundary twice is
  deleted, not restyled.
- No decorative badges, boxes, or headings used to create hierarchy. Hierarchy
  comes from size, weight and space.
- Single-sided coloured borders wrapping rounded cards are not used. Outlines
  are uniform or the edge is a divider.

## Tighter

- Column widths follow the target: rail 44, context 154, chat 296, page flexible.
- Header rows 42 px; navigation rows 29–30 px; control height 30–34 px.
- Gaps 4–12 px, mostly 6. No 16 px gap where 6 will do.
- Radii 4–5 px for controls and rows, 6 px for the composer.
- Text scale: one title size, one body size, one secondary size. Small labels are
  for state, never for extra headings.
- Nothing scrolls in a 100 px slot. If a panel needs a scroll box, it needs a
  place in the sidebar, not a squeeze into the context column.

## More feeling

- Every control is tactile: thin full outline, restrained top highlight, subtle
  neutral gradient, ~1 px raised edge; pressing settles it with an inset/edge
  change. No bounce, no keycap pedestal, no gloss.
- Focus is always visible and stronger than hover. Hover is a lightening, not a
  colour change.
- Blue marks selection and primary action only: active rail item, selected tab,
  Send. It is not used for decoration.
- Motion is short and purposeful (state settle, panel open), and respects reduce
  motion.
- Materials: charcoal/graphite surfaces with a clear step between rail, sidebar,
  page chrome and chat. Separation by tone and a 1 px line, not by shadow stacks.

## How a change is judged

1. Screenshot the built page at 1280 × 860 in dark mode, the same view as the
   mockup fragment.
2. Compare against the mockup for the three words: is anything duplicated
   (clean), anything looser than 42/154/296 (tight), anything flat or
   non-reactive (feel)?
3. Blind preference against the previous build. If the difference is not visible
   without a description, it is not done.
4. Light mode and reduced motion are checked in the same pass, not later.
