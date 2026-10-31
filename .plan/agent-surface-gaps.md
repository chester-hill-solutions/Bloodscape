# Agent-surface gaps — features a person has and an agent does not

Scan of the person-facing surface (89 commands in `CommandCatalog`, plus `BrowserController`'s public
mutators) against what the agent can actually see and do (33 capability-gated MCP tools and the
hand-built verb seam in `AgentActionPerforming`).

Scope rules used throughout: the agent is bound to its **own profile and its own space** and may act on
**tabs it opened** (`read:sidebar`, `read:page`, `act:tabs(own)`, `act:page`, `ask:user`). A gap below is
"safe inside that scope but not exposed", or is explicitly marked as a boundary decision.

## Snapshot

- Person: 89 commands (`Sources/BaseKit/CommandCatalog.swift`), 67 implemented, 22 in
  `CommandCatalog.unimplemented`.
- Agent: 43 tools (`Sources/AgentSurface/ToolCatalog.swift:102,217,402,415,439`).
- Actions: 7 model verbs + 6 page verbs (`Sources/BaseKit/AgentActionPerforming.swift`,
  `AgentPageActing.swift`).
- Only four of the 89 commands have a direct tool equivalent: `newTab` → `open_tab`,
  `archiveTab` → `close_tab`, `pinTab` → `pin_tab`, `moveToFavourites` → `move_tab`. Everything else
  was hand-built.

**The structural cause.** The agent surface never uses `CommandRegistry`/`perform(CommandID)`
(`BrowserController.swift:1279-1332`). It has a parallel, hand-curated verb list. Every new person
feature therefore starts life as an agent gap unless someone adds it twice. The commands themselves are
*not* drop-in: most resolve a target from `activeSpace`/`activePane` — the person's, not the agent's — so
wiring `perform(cmd.zoomIn)` into a tool would zoom whatever the person is looking at. New tools need
target-scoped controller methods like `agentNavigate`, not a command forwarder.

---

## Status after this pass

Landed from the batch below: pane truth (B2, B3), live tab state on `get_tab` (B1), `reload` / `stop` / `go_back` / `go_forward` (A1–A3), `set_zoom` (A4), `set_pane_width` (A6), and `restore_last_closed` (A14). The tables remain the scan that found the rest.

## A. Actions the agent cannot perform

| # | Feature | Person path | What is missing | Authority | Effort |
|---|---|---|---|---|---|
| A1 ✅ | Reload / force reload | `cmd.reload`, `cmd.forceReload` | no tool. `navigate` to the same URL is not equivalent (cache, POST resubmission) | `act:tabs(own)` | S |
| A2 ✅ | Stop loading | `cmd.stopLoading` | no tool | `act:tabs(own)` | S |
| A3 ✅ | Back / forward | `cmd.back`, `cmd.forward` | no tool; history is only reachable by re-`navigate` | `act:tabs(own)` | S |
| A4 ✅ | Zoom in / out / actual size | `cmd.zoomIn/Out/ActualSize` → private `adjustZoom`/`setZoom` (2067-2072), which act on `activePane` | no tool; zoom is not readable either | `act:tabs(own)` | S |
| A5 | Mute / unmute | `cmd.muteTab` → private `toggleMute` (1612) | no tool; muted state is engine-only and not in any payload | `act:tabs(own)` | S |
| A6 ✅ | **Pane width (contain / 1024 / 1280 / 1440)** | `cmd.cyclePaneWidth` → private `cyclePaneWidth` (2012); public `setPaneWidth(_:for:)` (2024) | no tool, and `width_mode` is not in any read payload | `act:tabs(own)` + own-pane check | S–M |
| A7 | Equalize panes | `cmd.equalizePanes` → public `equalizePanes()` (656) | no tool | `act:tabs(own)` (own space) | S |
| A8 | Rotate pane group (row ↔ column) | `cmd.toggleSplitOrientation` (1450) | no tool; arrangement is readable, not writable | `act:tabs(own)` | S |
| A9 | Resize split | divider drag → public `resizePaneSplit(id:fraction:)` (1514) | no tool | `act:tabs(own)` | M |
| A10 | Open / close a split, place a tab in one | `cmd.addSplitView` (Duplicate Tab), `cmd.closeSplitPane`, drag-to-split → `placePaneItem`, `togglePaneGroup` | no tools; the agent cannot see two tabs side by side | `act:tabs(own)` | M |
| A11 | Focus pane / focus (expand) mode | `cmd.nextPane`/`previousPane` → `focusPane(by:)` (1548), `cmd.togglePaneFocus` (630) | no tool; `expanded_pane_id` is readable only | `act:tabs(own)` | M |
| A12 | Activate a tab (show it) | tab click → `select(item:inPane:)` (826) | no tool. Showing the agent's space is a *visible* change to the person's window (§8), so this is a product decision, not plumbing | needs decision | M |
| A13 | Reorder within a tier | `move` with index → public `move(itemID:to:at:)` (1661) | `move_tab` sets only the tier | `act:tabs(own)` | S |
| A14 ✅ | Restore last closed tab / undo an archive | `cmd.reopenClosedTab` (1305) | no tool, even though `close_tab` is exposed | `act:tabs(own)` | S |
| A15 | Clear unpinned tabs | `cmd.clearUnpinnedTabs` (1801, private) | no tool; bulk archive, so an L3-shaped action | `act:tabs(own)` | M |
| A16 | Find in page | `cmd.find`, `submitFind` (public) | no tool (low value: page text reads already exist) | `act:tabs(own)` | M |
| A17 | Spaces in its own profile | `cmd.newSpace`, `nextSpace`, `previousSpace` | no tools; `act:spaces` is granted by nothing and required by nothing | `act:spaces` | M |
| A18 | Undo / redo its own actions | `cmd.undo`, `cmd.redo` (undo stack) | no tool. `AGENT-SURFACE.md:181` already lists `undo` in the first cut | `act:tabs(own)` | S–M |
| A19 | Batch open | — (spec `open_tabs`) | no tool (`AGENT-SURFACE.md:163`) | `act:tabs(own)` | S |
| A20 | Select an option in a `<select>` | person click | Built: `select_option` by exact label/value, handle/selector and optional frame, with duplicate/disabled refusal and element-only verification. [Native controls](native-controls.md) | `act:page` | Built |
| A21 | Explicit agent cursor | — | no tool; spec lists `agent_cursor` as presentation. `click`/`click_at`/`type_text` draw it implicitly; there is no way to point at something *without* acting | `act:page` | S |

Already in the spec's first cut and still unbuilt, beyond the table: `go_back`, `go_forward`, `reload`,
`stop`, `archive_tab`, `create_space`, `focus_space`, `switch_profile`, `open_split`, `close_split`,
`undo`, `explain_last_action`, `get_selection`, `list_bookmarks`/`add_bookmark`,
`set_setting`, `list_library_items`/`read_library_item`, boosts. See `AGENT-SURFACE.md:157-180`.

---

## B. State the agent cannot read (the read-then-act half)

These block or degrade the actions above, and some are gaps on their own:

| # | State | Source | Where it is missing | Why it matters |
|---|---|---|---|---|
| B1 ✅ | `is_loading`, `can_go_back`, `can_go_forward`, `zoom`, `is_muted`, `progress`, `failure` | `LiveTabState` | `ItemPayload` (`BrowserSnapshot.swift:1078`) carries only persisted `title`/`url`/`tier`/ids | The agent cannot confirm a load, decide whether Back is possible, or report why a page failed. `AGENT-SURFACE.md:158` promises `get_tab.loading`; it was never built |
| B2 ✅ | Which tab each pane shows | `ContentPane.itemID` | `PaneSharePayload` (`:943`) and `PaneLayoutPayload.pane` (`:963`) carry only `pane_id` (+`share`) | "Look at that pane" is unimplementable; `pane_layout` describes geometry with no content |
| B3 ✅ | Pane viewport width | `ContentPane.widthMode` | same payloads | A responsive-layout check cannot know whether it is seeing 375 px or 1440 px — directly relevant to `screenshot` |
| B4 | Order index within a tier | `Space.items(in:)` | `ItemPayload.tier` only | Reorder cannot be planned or verified (A13) |
| B5 | Archived entries / last closed | `SidebarItem.isArchived` present, archived rows filtered out of `list_tabs` | `BrowserSnapshot.swift:137` — "Archived entries are not exposed by M4" | `restore_last_closed` (A14) has nothing to name |
| B6 | Tab ownership (which tab this session opened) | `agentTabSessions` in `BrowserController` | not surfaced; `get_cooperation` covers *shared* tabs only | An agent cannot tell its own tabs from a shared one, or clean up precisely |
| B7 | Person's current selection | `clearSelection`/`copySelection`; page selection | not exposed (spec lists `get_selection`) | Probably deliberate: the person sends a selection explicitly via a turn. Record the decision either way |
| B8 | Last agent action / audit | `AuditLog` + activity seam | no `explain_last_action` tool | The person's activity list exists; the agent cannot answer "what did I just change?" |

---

## C. Capability dead-ends

`SessionGrant.Capability` defines twelve authorities; five are required by a tool
(`PolicyEngine.swift:265-350`). Of the rest, only `navigate:file` is reachable at all:

| Capability | Required by | Notes |
|---|---|---|
| `act:tabs(any)` | — | `isAgentAccessible` (`BrowserController.swift:2447`) never consults it; sharing stays person-initiated |
| `act:spaces` | — | no space tool at all (A17) |
| `act:profile` | — | used as a *denial reason* only; no tool targets another profile (correct) |
| `download` | — | `list_downloads` needs `read:sidebar`, by design |
| `execute:javascript` | — | no JS tool; `javascript:` URLs are denied outright |
| `net:local` | — | no verb |
| `navigate:file` | `navigate` to `file:` | denied by default; the only capability with a real, refused path |

**The honesty problem:** `request_permission` accepts *any* capability
(`AgentSurfaceHost.swift:1365-1395`) and records the approval, so a person can approve `act:profile`,
`download` or `execute:javascript` and nothing changes. Worse, approving a `mutating` capability flips
`capabilities.isReadOnly` to false for a session that still cannot mutate anything. Either restrict the
requestable set to capabilities a tool actually requires, or build the verbs.

---

## D. Deliberate exclusions (do **not** "fix" these)

| Area | Commands | Reason |
|---|---|---|
| Profile switching/creation | `changeProfile`, `newProfile` | reaches the person's logged-in identity; locked decision 4 (§6) |
| The person's tabs and spaces | — | `act:tabs(any)` unused on purpose; sharing is person-initiated (`get_cooperation`) |
| Chrome / app | sidebar, toolbar, terminal, agent bar, command palette, settings, updates, quit, print, save-page, full screen | not browser state; full screen is measured-destructive (`CommandCatalog.swift:40-50`) |
| Library / notes / easels / boosts | `openLibrary`, `newNote`, `newEasel`, `viewBoosts`, … | separate product surfaces, most unimplemented |
| Clipboard | `copyURL`, `copyURLAsMarkdown`, `copyURLAsQuote`, "copy answer" | person affordances; agent output is the reply itself |
| Agent supervision | `shareTabWithAgent`, `takeOverTab`, `toggleAgentPause`, `askAgent` | authority *over* agents, not by them |
| Folders / tidy sidebar | `newFolder`, `collapseAllFolders`, `expandAllFolders` | unimplemented in the product |

---

## Suggested first batch

Ordered by value per unit of risk, and deliberately read-first where a read unblocks the write:

1. **Pane truth** (B2, B3): add `item_id` and `width_mode` to `PaneSharePayload`/`pane_layout` leaves.
   Read-only; no new authority; makes every layout tool below testable.
2. **Live tab state** (B1): add `is_loading`, `can_go_back`, `can_go_forward`, `zoom`, `is_muted` to
   `get_tab` (the spec already promises `loading`).
3. **Navigation pack**: `reload`, `stop_loading`, `go_back`, `go_forward` — target-scoped like
   `agentNavigate`, one capability, no new state model.
4. **View pack**: `set_zoom` (explicit value, not step-by-step) and `set_pane_width` (explicit mode, not
   cycle — idempotence is the `pin_tab` lesson) plus `cycle_pane_width` if a human-parity verb is wanted.
5. **Close safety**: `restore_last_closed` (A14), because `close_tab` is already exposed.
6. **`move_tab` index** (A13): one extra optional argument, reuses `move(itemID:to:at:)`.
7. **Layout pack** (A7-A11): `focus_pane`, `equalize_panes`, `rotate_pane_group`, `resize_pane_split`,
   then `open_split`/`close_split` with a pane-ownership rule (`foreignItem` is the precedent).
8. **Decide, don't guess**: activate/show (A12), person selection read (B7), spaces (A17), `undo` (A18),
   and the capability set exposed to `request_permission` (C).

Every new verb needs the same three things the existing ones have: a descriptor, a `PolicyEngine`
capability row, and a target-resolution rule that refuses anything outside the agent's own space and
profile. That last part is why the command registry cannot simply be forwarded.
