# Harbour — approved product design target

> **Authority update, 2026-11-14:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan. Approved design specification. Scheduling and implementation status are maintained in the canonical plan; the saved mockup is not browser acceptance.

**Approved:** 2026-11-11, by the user: “This is our goal, put it in the plans.”\
**Status:** approved design direction; the Harbour shell is implemented on
`feat/harbour-har1` (rail, context sidebar, chat/agent panel, settings, profiles),
with space/folder organization and adaptive layouts still open.\
**Implementation priority, 2026-11-14:** the user directed Rust, Rune and redesign implementation to proceed now. The [basic-browser checklist](basic-browser-validation.md) remains cutover/release acceptance, not a start prerequisite. Follow the canonical plan for the first Rune/Harbour page and technical dependencies; no gate pass is claimed.

## Reference and authority

The selected reference is the **single dark browsing-and-chat page with the claw Snip tool and the Crab logo below the window controls**:

- [Open the saved mockup](design/harbour/approved-dark.html).
- [Editable mockup source](design/harbour/approved-dark.fragment.html).
- [Snip claw icon](design/harbour/snip-crab-claw.png). The Crab brand mark is embedded in the mockup and comes from the existing app icon.

These files are stored in the repository; the goal does not depend on the chat's visualization directory. The standalone preview contains the same selected design, wrapped for browser viewing; preview icons may require the bundled preview runtime's network resources.

This target supersedes earlier single-sidebar diagrams and the earlier broad screen gallery **for visual direction**. Their feature inventories and behavioral contracts still apply. The heavily beveled Neo-Aqua treatment and oversized glass pills are superseded. During further design iteration, show **one page at a time** unless the user asks for broader coverage.

The HTML is an interactive design mockup with fictional venue content and simulated agent delivery. It is not evidence of shipped browser behavior. Its Snip preview crops a cloned DOM surface; production Snip must capture actual rendered page pixels.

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
| Overall | Neutral, compact desktop chrome with blue selection and action accents; dark mode is the approved reference. Retain support for light mode and accessibility preferences. |
| Surfaces | Charcoal/graphite in dark mode; neutral surfaces in light mode. Subtle material separation and edge highlights; content stays readable and website styling remains the website's. |
| Blue | Clearly visible on the active rail item, selected tab and primary send/action control. Blue remains part of the identity; the rejected treatment was excessive bevel/shine and bulk, not the existence of blue. |
| Corners | Around 4–5 px for controls/selected rows, 6 px for the composer and 8 px for the outer mock window. Avoid large pill-shaped controls and oversized rounded panel frames. |
| Spacing | Tight, consistent desktop spacing. Reference headers are about 42 px; compact navigation rows about 29–30 px; gaps mostly 4–12 px. Preserve readable type, keyboard access and adequate pointer/touch targets. |
| Buttons | Tactile through a complete thin outline, restrained top highlight, subtle neutral gradient and roughly 1 px raised edge. Pressing visibly settles the button with an inset/edge change; no thick keycap pedestal, harsh glossy stripe or exaggerated bounce. |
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
