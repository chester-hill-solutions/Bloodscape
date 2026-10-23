# crab-browser design concepts

Created using the built-in imagegen tool. These are design proposals, not screenshots of shipped features.

## Delivered files

- `crab-browser-coop-mockup-v2.png`: simplified second pass; removes the permanent inspector, consolidates session controls into one bottom bar, removes duplicate tabs and navigation, and gives the two pages the recovered width. Full prompt: `mockup-v2-prompt.md`.
- `crab-browser-coop-mockup-v1.png`: 1586 × 992 browser concept.
- `crab-navigator-icon.png`: 1254 × 1254 RGBA icon, with genuine transparency and no N.
- `crab-navigator.icns`: native macOS icon container, verified at 16–1024 pixels with transparency retained. Packaged from the generated artwork; no app bundle was changed.
- `Crab.iconset/`: standard-size PNG representations for app integration.

## Documentation basis

- README.md: native macOS browser, sidebar spaces, n panes, command palette, archive.
- ARCHITECTURE.md §3 and §7: three sidebar tiers, themed profile-scoped spaces, native design system.
- AGENT-SURFACE.md §8: distinct agent tabs, visible agent cursor, audit-derived activity, reversible browser actions, session cleanup.
- AGENT-SURFACE.md locked decision 4 and §6: dedicated agent profile and plain-language session scope.
- FIELD-NOTES.md and ROADMAP.md: agent work must be visible and must not interrupt the human's foreground workspace.

## Design notes

The second pass supersedes the first layout: activity and permissions move behind compact controls, while session status, Pause, and Take over stay visible. Agent tab provenance and the coral cursor remain. The approved app icon is unchanged.

The primary web document remains the human's workspace. An adjacent live pane reveals agent research without taking the human's focus. Agent-owned tabs use a separate provenance grouping; session access, activity and controls sit in a narrow inspector. Pause, Take over and Keep tabs are proposed control affordances. Agent tabs, the cursor, the activity surface, and reclamation are marked designed but not built in the docs read for this mockup. All example page content is fictional.

The icon follows the user's Netscape Navigator direction: coral crab, teal celestial globe, curved horizon, and stars. The final revision removes the N entirely. The app mockup uses contemporary Mac chrome rather than a retro skin.

## Full browser mockup prompt

Use case: ui-mockup.
Asset type: one high-fidelity desktop screenshot mockup of crab-browser, a native macOS browser for human-agent cooperation. Produce a landscape image, approximately 2400 by 1500 pixels, with exceptionally crisp, readable typography.
Primary request: Design the actual browser interface described below. This is a polished implementable product design based on project documentation. A person continues working in their own browser pane while a local agent researches in separately marked tabs and an adjacent live pane; the human can see the agent's actions, scope its session access, pause it, take over its tab, and undo a browser action. Visually make ordinary web content the majority of the application.

Visual direction: quiet contemporary Mac application, precise and tactile, rounded 14px outer window corners, slim hairline separators, off-white main surfaces, very pale warm-gray translucent sidebar, deep petrol teal used sparingly for agent activity, restrained coral-red accent for the agent cursor and small identity marks. Use SF Pro-like neutral sans-serif for browser chrome, a tasteful editorial serif only for the web document's large title. Original design; no copied Arc assets. This palette coordinates with a nostalgic app icon of a coral crab embracing a dark teal globe, without any letter N. The interface itself is modern rather than a retro browser skin. Strong typographic hierarchy, disciplined spacing, no decorative gradients, no purple.

Composition: a single straight-on Mac application window filling 96 percent of a plain very light neutral canvas, no laptop, no monitor, no desktop wallpaper, no presentation labels or explanatory arrows outside the UI. Use a 4-column structure: a narrow 240px left sidebar, two large adjacent real web-content panes with a combined width around 1100px, and a restrained 300px right activity inspector. A unified slim toolbar crosses the top of the content area; native red/yellow/green window controls sit above the sidebar. The two web-content panes should occupy about two thirds of the usable screen. No oversized chatbot area.

Sidebar:
At the top, a tiny red crab over a dark teal globe icon and lowercase wordmark "crab"; no letter N in the mark. A compact space selector reads "Research" with a small space dot and chevron. Below it a row of four small favorite icons. Sections are clean flat lists, not cards.
Section "PINNED": "Product brief", "Research notes".
Section "YOUR TABS": a softly selected "Product brief"; then "Design references", "Reading list". Simple monochrome favicons and small close controls on hover-like selected state.
Below a spacious separator, a clearly distinct "AGENT TABS" section with a small count "3" and a teal "Codex" session label. Its rows read "Cooperative interfaces", "Command patterns", "Source index". The first agent row has a small teal "LIVE" badge, thin teal leading marker, and is linked visually to the agent pane. Give these rows subtle teal-tinted backgrounds so ownership is legible. A footer for that session reads "Keep tabs" and "Clear session". At the very bottom of the sidebar: "+ New tab", "Archive" with a small "12", and tiny space-switcher dots. Agent tabs are a view of provenance, not another browser window.

Toolbar:
Back, forward, reload, then a centered rounded address field reading "docs.example.com/product-brief". On the right, a small split-pane icon, a compact presence chip "Codex is researching" with a teal active dot, and a sidebar toggle. Thin, native controls with plenty of breathing room.

Main human pane, around 58 percent of the central content width:
A slim pane strip reads "Product brief" with a muted outlined "You" label on the right. Render an ordinary elegant web document editor, with small neutral app navigation at its top and a tiny breadcrumb "Workspace / Product brief". The web document has a tiny muted "DRAFT" eyebrow; then a large editorial title on two lines, "A browser built for two". Under it, a light gray subline "Working notes". Body copy is short, legible, realistic document text:
"Keep the person in control while the agent does the legwork."
Then a section heading "What good cooperation feels like" and three generously spaced checklist rows:
"Keep my workspace in view"
"Show where the agent is working"
"Make every action easy to review"
Below, a quieter section "Questions to explore" with two short bullet lines, "How do we hand a tab back?" and "What should stay private?" Add a small calm comment marker in the document margin. This is editable page content, not a browser landing page or dashboard.

Adjacent live agent pane, around 42 percent of central content width:
A slim light-teal pane strip reads "Cooperative interfaces" and a compact "Codex · Live" label; a small "Take over" button is visible at its far right. Below is that pane's own slim address row "research.example.com/interfaces". Display a believable, clean web article with small masthead "FIELD NOTES", an eyebrow "INTERACTION DESIGN", a bold heading "Designing cooperative tools", two paragraphs, and section heading "Make the handoff visible". Highlight a short paragraph with a faint translucent teal tint and fine outline. Over that paragraph, draw a distinct small coral arrow cursor with a neat dark-teal label "Codex", visibly different from a human pointer. The page remains clean; this marker clearly belongs to the browser overlay. At the bottom of the pane a quiet teal strip says "Reading source 2 of 3" with a tiny animated-looking progress indicator.

Right activity inspector:
A clean flat panel, not a chat thread. Heading "Agent session", small overflow and close controls. Under it a small circular agent glyph, "Codex", and green/teal "Working · Local" status.
A compact task block shows small label "YOUR REQUEST" and readable text "Compare these sources and draft a summary."
A subtle collapsible scope block labeled "Session access" contains concise rows "Research profile", "Read pages", "Own tabs only". A small muted line beneath reads "Personal profile stays private".
Below a divider, heading "Activity" with small link "View log". A vertically connected, chronological list:
"Opened 3 research tabs" with a small timestamp "14:32"
"Read Command patterns" with timestamp "14:33"
"Reading Cooperative interfaces" as the active teal step
Each event has a small appropriate status icon and the active event has a thin teal indicator. Beside the first event include a small readable "Undo" link for the reversible browser action.
Below the list a modest document-result preview reads "Summary draft" and "2 of 3 sources added", with a simple document icon and compact "Open draft" action. Make it feel like a view of the session's output, not a generic dashboard card.
At the bottom of the inspector, aligned in one row, a prominent deep-teal "Pause agent" button and a quieter "End session" control. Below these, small muted line "Tabs are cleared when this session ends". Maintain ample space between the activity and the controls.

Bottom status bar: a very thin line across the window, small text "2 panes", a subtle local connection dot with "Local agent connected", and right-aligned "⌘K Commands".

Constraints: This is one coherent single application screenshot. Pixel-clean alignment, complete readable words, consistent realistic icons, sharp text, correct macOS traffic lights, disciplined margins and no overlapping elements. No enormous headings outside the browser, no invented analytics, no charts, no neon, no floating cards over the content, no bot mascots, no holograms, no code, no protocol jargon such as MCP/CDP/CEF/tokens, no letter N in app branding, no watermark. The central web pages are the focal point, with native navigation and visible agent cooperation surrounding them.



## Initial icon prompt

Use case: logo-brand.
Asset type: finished macOS browser application icon, single square PNG, 1024 by 1024, transparent canvas outside the icon silhouette.
Primary request: A Netscape Navigator style app icon, but with a crab taking over it. Make this a witty, beautifully crafted homage to the classic 1990s Netscape Navigator emblem: a circular midnight-blue and deep petrol-teal celestial globe, an ivory serif capital N rising over a curved ocean horizon, a tiny restrained star field, and a warm coral-red crab physically climbing over the front and top of the emblem and claiming it.
Composition: one large centered circular globe with no rounded-square background tile. The globe occupies about 76 percent of the square; crab claws may extend to 90 percent of the square, with at least 5 percent safe padding. The crab is the dominant new silhouette: a broad simple coral shell overlapping the lower half of the N, two raised asymmetrical substantial claws gripping the upper sides of the N like it is taking command, three short articulated legs on each side wrapping around the globe rim. The ivory N is partially occluded but still recognizable. Express taking over through pose and overlap, not destruction. A charming confident crab with tiny dark eyes, no face or human expression. Both crab and globe must read clearly at Dock size.
Style: nostalgic early-web desktop icon, a polished 1990s illustrated software badge with carefully controlled modern craft. Subtle enamel-like depth, warm highlight across the red shell, delicate dark dimensional rim around the orb, smooth restrained shading, crisp bold edges. Not photorealistic, not pixel art. The reference is the classic Navigator teal-and-black horizon with its ivory serif N. Add only two or three small stars. Preserve an uncomplicated, memorable silhouette.
Palette: deep petrol teal upper globe, midnight navy lower ocean, ivory letter and horizon highlight, vivid vermilion/coral crab, restrained pale-gold highlights.
Text: only the single serif capital letter "N", partially hidden by the crab. No other lettering, no wordmark.
Constraints: transparent background beyond the silhouette; no desktop, no device, no presentation mockup, no shadow floating outside the icon, no watermark, no border around the square, no alternate icons, no texture noise, no extra claws, no lobster tail. Produce the actual usable icon artwork.

## Final icon revision prompt

Use case: precise-object-edit.
Input image: edit target, the crab-over-globe application icon.
Primary request: Remove the ivory capital letter N completely. Reconstruct the globe behind every part of the removed letter seamlessly: deep teal starry upper sky, the thin curved ivory-gold horizon, dark blue ocean below. There must be no letters or typography anywhere in the final image.
Preserve everything else exactly: the same coral-red crab shell, two raised claws and all leg shapes, the same pose and placement, the same eyes, the same circular midnight-and-petrol-teal globe, subtle golden globe rim, three stars, colors, material rendering, highlights, composition, square canvas, scale and transparent background. The claws now curve around and claim the globe itself. Do not redesign or reposition the crab. Retain the actual alpha transparency outside the icon silhouette.
Output: a single finished usable macOS app icon asset on a transparent background.
