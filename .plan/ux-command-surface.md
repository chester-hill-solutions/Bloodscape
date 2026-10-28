# UX review — command surface, bloat, and the agent's place in it

Measured from `Sources/BaseKit/CommandCatalog.swift` on 2026-10-27, not estimated.

## What the numbers say

| | Count |
|---|---|
| Commands in the catalogue | 86 |
| Implemented | 63 |
| **Unimplemented, still drawn** | **23 (27%)** |
| With a keyboard shortcut | 40 |

Per category, total / implemented:

| Category | Total | Implemented | Consequence |
|---|---|---|---|
| application | 6 | 6 | fine |
| edit | 8 | 8 | fine |
| page | 9 | 9 | fine |
| tab | 25 | 25 | fine, but large |
| sidebar | 9 | 6 | three grey items |
| space | 7 | 4 | three grey items |
| file | 9 | **3** | six grey items in the first menu a person opens |
| library | 8 | **2** | six grey items |
| boosts | 3 | **0** | a whole menu of nothing |
| profile | 2 | **0** | a whole menu of nothing |

The disabled entries are the shape of the original Arc-like vision: Boosts, Easel, Notes, Library,
Import from Another Browser, New Little Window, Manage Spaces, folders. None of them exist. They were
drawn disabled on the macOS convention of "this exists, not yet" — which is honest, but it means the
File menu is two-thirds roadmap and two entire menus open onto nothing.

## What is missing, and it is the half that matters

The agent surface has **three** commands:

| Command | Shortcut | Menu |
|---|---|---|
| `cmd.askAgent` — Ask Agent About This Page | ⌘⇧A | Page |
| `cmd.agentWork` — Show/Hide Agent Work | **none** | Sidebar |
| `cmd.toggleAgentBar` — Show/Hide Agent Activity | **none** | Sidebar |

And the three actions that actually *are* the cooperation model are not commands at all:

- **Share this tab with the agent** — only reachable inside the sharing panel.
- **Take over this tab** — only reachable from the panel's per-tab row.
- **Pause / resume the agent** — only reachable from the cooperation controls.

Because they are not commands, they are also absent from ⌘K, from the menu bar, from the shortcut
sheet, and from the agent/MCP surface that is generated from the catalogue. The person's most
consequential actions are the least addressable things in the app.

There is also **no menu-bar presence of any kind** — no `NSStatusItem`, no `MenuBarExtra`. Agent
attention (the count dot) exists only inside the window, so a person working in another app cannot
see that an agent is waiting on them.

## Done in this pass

1. **Menus project only implemented commands** (`CommandRegistry.menuCommands(in:)`). The File menu
   drops from 9 entries to 3; Library from 8 to 2; **Boosts and Profile disappear entirely**.
2. **The ⌘K resting list shows only what exists** (`CommandRegistry.paletteCommands(matching:)`).
   Typing still surfaces an unbuilt command with "Not built yet", because someone asking for a feature
   deserves the answer rather than silence.
3. The catalogue is untouched: IDs are stable, the roadmap stays recorded, and the MCP/tool surface
   does not change.

## Proposed next slices

### A. Make the agent's three real actions addressable (1–3 files)

Add to the catalogue, with the same `Command` shape everything else uses:

| Command | Suggested chord | Why that chord |
|---|---|---|
| `cmd.shareTabWithAgent` | — (needs a session; palette-only) | choosing *which* agent is a picker, not a keystroke |
| `cmd.takeOverTab` | ⌘⇧E | "escape the agent"; unused, and near ⌘E |
| `cmd.pauseAgent` / `cmd.resumeAgents` | ⌘⇧P | symmetric pair, unused, mnemonic |
| `cmd.agentWork` | ⌘⇧Y | the panel people open most, currently unbound |

Then add an **Agent** menu (page → tab → space → agent → library …) so the cooperation model is a
first-class place in the menu bar rather than a corner of "Sidebar".

### B. Menu-bar element (1 new file + composition root)

An `NSStatusItem` that shows the attention count when an agent is waiting and opens a short menu:

- Open Agent Work
- Ask About This Page
- Take Over Current Tab
- Pause Agent / Resume
- (separator) Quit CrabScape

Content-free by construction: a count, never a page title or a prompt, matching the in-window dot's
existing rule (`AGENT-SURFACE.md` D2).

### C. Delete the bloat rather than grey it (catalogue + views)

- Remove the 23 unimplemented commands from the catalogue, and the views behind the ones that have
  them. This is the only way the roadmap stops being maintenance: every one of them is a menu item,
  a palette row, a shortcut-sheet line and a test fixture that must be kept honest.
- **`AgentSessionBar` is dead code** — `BrowserRootView` never mounts it, which this run's own capture
  proved (the surface it was supposed to be is the 380 pt `AgentWorkPanel`). It should be deleted, not
  maintained; its request card is the only part still in use and it should move to its own file.

Order: **C before A**, because A adds commands to a catalogue that C shrinks. B is independent and can
land any time.

## The "pick up and go" question

The browser's own path is now short: ⌘T → type → ⏎, ⌘K for everything else, ⌘⇧A to ask about the page.
The agent path is not: connect an agent (setup flow) → open work panel (unbound) → share a tab (panel
only) → wait → review work (panel only). Slice A collapses three of those four steps into keys, and B
makes the waiting half visible when the window is not focused. That is the difference between "an
agent-capable browser" and "a browser with an agent feature".

---

# The agent surface pattern

Two surfaces, and the rule that decides what goes where:

> **If it changes what the agent may do, it belongs to the sidebar. If it is what the agent said or
> produced, it belongs to the work panel.**

| Job | Home | Why there |
|---|---|---|
| Who is connected, setup | Sidebar **Agent** section | authority; set occasionally, must survive a click on the page |
| Share this tab, its goal | Sidebar | it grants authority |
| Shared tabs, take over, hand back, stop sharing | Sidebar | they are the authority itself |
| Pause / resume, disconnect | Sidebar | authority |
| Conversation, composer | Work panel | content |
| Review (claims, observations, approve) | Work panel | content |
| Activity log | Work panel | content |
| "2 to review" | Sidebar header badge → opens the panel | a notification, not a verb of its own |

## Duplication this removed

- **Connection** appeared in the panel (an "Agent connection" disclosure with readiness) *and* in the
  sidebar. The panel now shows one line — "Claude Code · connected" — with a **Manage** link that opens
  the sidebar section. The readiness view moved with it.
- **Review** appeared as a sidebar button *and* a panel tab. The button is gone; the sidebar header
  shows a **count badge** that opens the panel on Review. One verb, one home.
- The panel's now-dead `readiness` view and `isConnectionExpanded` state were deleted rather than left
  to rot.

## Resolved: one surface, one concept

Three flags used to open the same panel — `personTurns.isPresented`, `isWorkInboxPresented`,
`isAgentBarOpen` — and two commands drove different ones. Now:

- `BrowserController.isAgentWorkPresented` is the only gate (`personTurns.isPresented ||
  isWorkInboxPresented`). Conversation and Review are *sections* of one surface.
- `isAgentBarOpen`, `openAgentBar()`, `closeAgentBar()` and `toggleAgentBar()` are deleted, along with
  the never-mounted `AgentSessionBar` struct (≈170 lines) that was their only caller.
- `cmd.toggleAgentBar` is deleted; `cmd.agentWork` (⌘⇧Y) is the single opener.
- Escape and the window's panel gate both read `isAgentWorkPresented`.

The property the 18 old assertions protected — **no agent event may present the surface** — is kept and
now says what it means: those assertions read `isAgentWorkPresented`.

---

# ⌘K: ordering, not truncation

The palette rested in **catalogue order and stopped at 40 entries**. The catalogue then grew to 64
implemented commands, so:

- 24 commands were invisible until you already knew their name — a search surface that punishes
  not knowing the name is not a search surface;
- the visible 40 began with *About CrabScape* and *Settings*, because catalogue order is menu order,
  not usage order.

The fix is two changes that belong together:

1. **The resting list is complete.** Every implemented command is listed; the view scrolls. A
   command nobody can find is not really available.
2. **The resting order is usage-ranked.** `CommandUsage` counts invocations and stamps the last one;
   the score is recency-weighted frequency with a two-week half-life, so a weekly habit stays on top
   and last month's experiment sinks. Anything ever used outranks anything never used.

Rules that keep it honest:

- **Usage never overrides relevance.** A typed query is ranked by match quality first; usage only
  breaks ties. Typing `alpha` still returns the command *called* Alpha above one that merely contains
  the word, no matter how often the latter was used.
- **Usage never widens a query.** A frequently used command that does not match does not appear.
- **Deterministic.** Same registry + same usage ⇒ same list. A fresh install reproduces catalogue
  order exactly, so the first-run experience is stable rather than random.
- **Recording happens at the single choke point** (`BrowserController.perform`), so the palette, menus,
  shortcuts and context menus all teach the same ordering. Unimplemented commands are not recorded —
  trying *Print* must not promote it.

Persistence is best-effort (`command-usage.json`): losing it costs a slightly worse order, never data,
so every failure is swallowed. The workspace store takes the opposite approach for the opposite
reason.
