# Strip the chrome back

Status: implemented in the working tree — pane header, sidebar, status bar, omnibox and the Agent
panel header. Advanced agent controls live in a sheet opened from the Agent row / panel `⋯`.
Capture evidence is pending because the display is asleep; the code and tests are green.

Goal: make CrabScape feel like a browser first. Every agent control gets one home, every fact gets
one indicator, and the default window shows only what a person needs to browse.

This is a **hiding and merging** pass, not a capability cut. Pause, disconnect, review, hand back,
shared-tab authority, consent, page context, pane layout, terminal and every command stay reachable.

## Why the current window is heavy

The same fact is repeated across four surfaces:

| Fact | Current homes |
|---|---|
| An agent is connected | sidebar `Agent` header, pane-header work button, pane-header pause button, pane-header review tray, status-bar dot, menu-bar extra |
| Review work is waiting | sidebar `N to review` badge, pane-header tray count, Agent panel `Review` tab |
| A tab is shared / who controls it | sidebar access card, pane-header ownership chip, Agent panel context |
| An agent is working on this tab | pane-header dot, sidebar agent row dot, status-bar activity |
| The address host | pane header, omnibox, status bar |

The pane header alone can carry **eight** controls in 28 pt. The sidebar's `CooperationSection`
is a second control panel, and the Agent work panel is a third. A person has to learn three agent
surfaces before they can browse.

## Target window

```
┌──────────────────────────────────────────────────────────────┐
│ Sidebar (192)          │ Omnibox (back/forward/reload/address/⋯) │
│                        ├────────────────────────────────────────┤
│ Space  +               │ Pane header: title   Hand back  ⋯   ×  │
│ Favourites             │                                        │
│ ─────────────          │ Page                                   │
│ Tabs (pinned first)    │                                        │
│                        │                                        │
│ Agent  ● 2             │                                        │
│                        │                                        │
│ Archive  Settings      │                                        │
└──────────────────────────────────────────────────────────────┘
```

No status bar. No inline agent panel in the sidebar. No per-pane agent buttons.

## Surface-by-surface changes

### 1. Pane header — from 8 controls to 5

Keep: drag handle, favicon, title, `Hand back` (only when the person controls an agent-driven tab),
`⋯`, close.

Remove or move:

| Control | Move to |
|---|---|
| `person.2` work-panel button | sidebar `Agent` row / ⌘⇧A |
| Pause button | Agent panel `⋯` and menu-bar extra |
| Review tray count | sidebar `Agent` row badge / Agent panel `Review` tab |
| Host text | omnibox address (already there) |
| Loading spinner | omnibox reload ring (already there) |
| `Focused · Esc to restore` | `⋯` menu, or hover only |
| Ownership chip (`You control` / `Agent controls`) | Agent panel / sidebar `Agent` row |

Keep one agent signal in the pane: the small dot while a call is in flight on that tab. Remove the
second "last acted" dot from the sidebar.

The `⋯` menu becomes: `Focus Pane`, `Equalize Panes`, `Rotate Split`, `Move Pane`, `Close Tab`.
The item context menu stays under a `Tab Actions` submenu.

### 2. Sidebar — one list, one agent row

Remove:

- The `Pinned` and `Tabs` section headers. One list, pinned items first with a pin glyph and a
  divider.
- The `New tab` row. A `+` button joins the space header.
- The collapsible `AGENT` tab group. Agent tabs are listed in the Agent panel.
- The entire `CooperationSection`. Its connection, setup, share, hand-back and other-tab controls
  move into the Agent panel.
- The space dots in the footer. The space menu already lists and switches spaces.

Keep:

- Space menu (with `+` for new tab).
- Favourites row.
- One unified tab list.
- One `Agent` row: status dot, `Agent`, shared-tab count, review badge. Clicking opens the Agent
  panel. The `⋯` on hover offers pause, setup, disconnect.
- Footer: archive, settings.

The sidebar stays 192 pt. It never widens to 320 pt; the Agent panel is the only wide surface.

### 3. Agent panel — one header, two tabs, one composer

Header: `Agent` + connection dot + `⋯` + close. The `⋯` holds `Set up an agent…`, `Pause all
agents` / `Resume`, `Disconnect all`, `Save conversation` / `Stop saving`, and `Connection details`.

Tabs: `Chat` and `Review` (renamed from `Conversation` / `Review`).

Chat:

- Pending requests pinned at the top.
- Conversation turns.
- One composer: agent recipient (only when more than one agent), page-excerpt chip, text field,
  `Send`. The consent checkbox appears only when an excerpt is attached.
- Turn actions: `Follow up` is the primary button. `Revise`, `Copy`, `Keep` move into a `⋯` on the
  turn.
- `Activity`, conversation saving, revision state and source evidence move into a `Details`
  disclosure or the header `⋯`.
- Remove the separate page-context strip above the panel. The composer's chip is the one place.
- Remove the top `Add page text` button. `Use page excerpt` in the composer remains.

Review: unchanged content, minus the duplicate header controls.

Connection setup: one sheet from `⋯`, not an inline form in the sidebar.

### 4. Omnibox — one overflow

Keep: sidebar toggle, back, forward, reload, lock + address, `⋯`.

Move the split-view button into `⋯`. The menu becomes `History`, `Downloads`, `Split View`,
`Keyboard Shortcuts`, `Settings…`.

### 5. Status bar — remove it

The active title and load state are in the pane header and omnibox. Agent attention moves to the
sidebar `Agent` row and the menu-bar extra. Downloads show as a badge on the omnibox `⋯`. The
`⌘⇧O tabs · ⌘K commands` hint moves to the empty state and the omnibox placeholder.

If a bottom strip is still wanted, it should be one line: active title, load dot, agent dot. No pane
count, no agent port, no shortcut list.

### 6. First run and advanced surfaces

- First run: one card, three steps (`Open a page`, `Connect an agent`, `Ask`). No agent form in the
  sidebar.
- Terminal: ⌃` only; no visible chrome.
- Menu-bar extra: keep as the always-on agent attention surface.
- Workspace recovery banner: keep; it is rare and load-bearing.

## Implementation order

1. **Pane header** (`BrowserRootView.swift`, new `PaneHeaderMenu.swift` if needed): remove the four
   agent controls, host, spinner and focus label; keep handback, one dot, `⋯`, close. Update the
   drag-area control count.
2. **Sidebar** (`SidebarView.swift`): remove the section headers, new-tab row, agent group,
   `CooperationSection`, space dots; add the `+` and the `Agent` row. Keep the panel wiring in
   `BrowserController`.
3. **Agent panel** (`AgentWorkPanel.swift`, `CooperationSection.swift` split into a setup sheet):
   one header, two tabs, one composer; move activity/saving/revision into disclosures and `⋯`.
4. **Omnibox** (`OmniboxBar.swift`): move split into `⋯`.
5. **Status bar** (`BrowserRootView.swift`): remove it; move downloads to the omnibox `⋯` badge and
   agent attention to the sidebar `Agent` row.
6. **Docs and tests**: update `README.md`, `AGENT-SURFACE.md`, and any tests that assert the removed
   labels or counts. Add a structural test that the pane header has at most five controls and the
   sidebar has no `CooperationSection`.

## Verification

- Capture before/after at `900x650`, `1280x800`, `1600x1000` with the existing `hillclimb/capture.sh`
  fixture.
- Check the states that matter: plain browsing, agent connected, shared tab taken over (Hand back),
  pending request, review waiting, split panes, sidebar hidden.
- Keyboard: ⌘L, ⌘T, ⌘W, ⌘K, ⌘⇧O, ⌃`, Escape, Tab through the pane header and composer.
- The app's own gates: `./scripts/check.sh`.

## Non-goals

- Do not remove pause, disconnect, review, consent, handback, pane layout or the terminal. They move.
- Do not change the engine, the agent authorization model or the command registry.
- Do not add a second agent surface to replace the removed ones.
