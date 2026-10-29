# E1 design note — controller-per-window over one shared workspace

Status: **landed 2026-10-29** (DEC-5 shape 1). The note below is the design that was built; the
follow-up routing slice is recorded in §6 and in `MASTER-PLAN.md`'s E1 row.

This is the design note `MASTER-PLAN.md` §8 asks for before `cmd.newWindow` is touched. It exists
because the gap is not "the command is missing"; it is that `BrowserController` currently assumes it
is the only controller in the process, and a second window added without naming that assumption
would produce two writers over one model.

## 1. The decision this implements

`DEC-5` offers two shapes:

1. **One controller per window over one shared workspace** (recommended).
2. One workspace per window.

This note designs shape 1. Shape 2 is not a smaller change: it makes windows independent documents,
which changes what "the agent lists both" and "move a tab between windows" even mean. Shape 1 keeps
`Workspace` as the single source of truth, which is the property the agent boundary and the undo
stack already rely on.

## 2. What is actually shared, and what is per-window

| Thing | Owner | Why |
|---|---|---|
| `Workspace` (windows, spaces, tabs, profiles, archive, work items) | **One shared instance** | It is the persisted document and the authority key. Two copies would make tab IDs ambiguous. |
| `HistoryStore`, `DownloadStore`, `BrowserSettings` | Shared | Process-wide facts, not window facts. |
| `WorkspaceStore` (save/recovery) | Shared | One document, one writer. |
| Active window / active space / pane selection | **Per window** | This is what a person means by "the other window is showing something else". |
| `tabsByItem` (live engine tabs) | **Per window**, but registered globally | A tab is displayed by the window that owns its pane; the agent still addresses it by durable `itemID`. |
| Undo stack | Shared, with entries carrying a window ID | Undo must not apply a change to a window that no longer exists. |
| Agent surface | Shared | One socket, one policy, one audit log. It lists every window. |

`Workspace` already models multiple windows (`Sources/BaseKit/Workspace.swift`), and the agent tools
already address tabs by durable ID rather than by controller. The schema is not the gap.

## 3. Proposed ownership

```
AppDelegate / CrabApp
  └── WindowRegistry            (one per process)
        ├── shared Workspace, stores, settings
        ├── shared AgentSurfaceHost
        └── WindowSession[windowID]
              ├── BrowserController   (one per window)
              ├── NSWindow
              └── pane tree / active space / selection
```

- **`WindowRegistry`** owns the lifecycle: create, close, focus, and the mapping from `WindowID` to
  `WindowSession`. It is the only place that knows "which controller is key".
- **`WindowSession`** is the per-window state the controller currently keeps privately: active space,
  expanded pane, pane focus, and the window's `NSWindow`. Extracting it is the first commit, before
  any second window exists, so the extraction is verifiable with one window.
- **`BrowserController`** keeps its current responsibilities for *its* window. It takes a
  `WindowID` and a reference to the shared workspace instead of owning either.
- **Commands** route through the registry: a menu command acts on the key window's session; an
  agent command names an item, and the registry resolves the item's space → window → controller.
  A command with no owning window is refused with a typed error, never applied to "the" controller.

## 4. Command routing rules

1. **Person commands** (`⌘T`, `⌘W`, `⌘N`, full screen, print) go to the key window's session. If
   there is no key window, they are disabled — not silently applied to another one.
2. **Agent commands** carry an item ID or a window ID. The registry resolves the owner. A tab in a
   background window is still readable/actable through its own engine tab, exactly as an offscreen
   tab is today; focus is not a precondition.
3. **Window-scoped commands** (`list_windows`, `new_window`, `close_window`) go to the registry.
4. **A closed window's controller** is removed from the registry before its `NSWindow` is released.
   A late agent call naming one of its tabs returns `noSuchItem`, not a use-after-free.

## 5. Persistence and restore

- `Workspace` already carries every window, space and pane. The registry saves the same document it
  does today; the only new persisted fact is which window was key, and that belongs in settings, not
  in the workspace document.
- On launch, the registry creates one `WindowSession` per `Workspace.windows` entry. A window whose
  panes are empty is still restored if the model says it exists; a model with no windows falls back
  to the current bootstrap window.
- Closing a window removes it from `Workspace.windows` through the same undoable controller path a
  person's close uses. Closing the last window is the app's quit path, not an empty registry.

## 6. Agent surface changes

**Landed 2026-10-29.** The seams below are the `WindowRegistry` itself
(`Sources/Features/WindowRegistryAgentSeams.swift`): every item-addressed call resolves
item → window → controller, so a tab in the second window is read and acted on by the controller
that owns its browser. `agentOpenTab` uses the key window (or the window owning an explicit
`space_id`); reclaim, detach and cooperation-session-end fan out; page-session routing and person
turns go to the controller that owns the tab's page; `agentRestoreLastClosed` tries the session's
window first; `agentCooperationSnapshot` aggregates. A new window created at runtime now gets its
own agent space, and one `AgentActivityModel` is shared by every controller so the session is known
to the window that owns the tab.

The live red-button re-run found and fixed a second defect: closing a window with a live browser
while another window remained crashed (`EXC_BAD_ACCESS` inside Chromium Embedded Framework from an
autorelease-pool pop). The registry owns each `NSWindow`, so `isReleasedWhenClosed = false` is
required; without it AppKit released the window a second time and the engine's view teardown ran on
freed state. The close is also deferred out of `windowShouldClose` rather than re-entering AppKit's
close query. Verified live: close one of two windows (app and the other window stay, the surviving
window still reads a page over the agent surface), then close the last window (exit `0`).

The remaining two E1 gaps are closed in the same slice:

- **Menu bar.** `AgentMenuBarExtra` takes the registry, not the first controller. Its label reads the
  shared `AgentActivityModel`; its actions go through `WindowRegistry.perform` to the live key
  controller; enablement and the pause title read the key controller. Closing the first window
  leaves the extra present and working — verified live by pausing/resuming from the menu after the
  close and reading `get_cooperation` (`isPaused` flipped each way).
- **Shared stores.** `HistoryStore`, `DownloadStore` and `SettingsStore` are value types, so passing
  one value to each controller gave each a copy. `SharedHistory`, `SharedDownloads` and
  `SharedSettings` (one observable box per concern, owned by the registry) are now the single
  source; the controller's `history`, `downloads` and `settings` are computed views over them, and
  `FilterList.compiled(for:)` is the one compiled blocklist, rebuilt once per change. A visit, a
  download or a setting changed in the second window is read from the first; `CRAB_SHARED_STORES_SMOKE=1`
  prints `SHARED-STORES … shared=true` live, and `WindowRegistryTests` proves the history/download
  directions.

- `list_windows` already reads the workspace; it needs no change beyond the controller being able
  to resolve every window's live state.
- `get_active_context` reads the **key** window from the registry rather than from a controller
  singleton.
- `AgentSurfaceState.activeWindowID` becomes the registry's key window, passed in by the
  composition root, not a controller property.
- The single-client socket, policy, audit and profile rules are untouched: one host, one boundary.

## 7. Tests to write first

These are the regression tests that must fail before the extraction and pass after it:

1. `WindowRegistryTests`: create two sessions over one workspace; each has its own active space;
   closing one leaves the other and the workspace intact.
2. `CommandRoutingTests`: a person command acts on the key window only; an agent call naming a tab
   in the other window reaches that tab and not the key window's.
3. `PersistenceTests`: two windows round-trip through `WorkspaceStore`; the key window is restored.
4. `AgentSurfaceTests`: `list_windows` reports both; a session can read a tab in the non-key window;
   a closed window's tab is `noSuchItem`.
5. `FullScreenSmoke`: still `1/1/1` with two windows open, targeting the controller's own window.

## 8. Rollout

1. **Extract `WindowSession`** with one window. No behaviour change; all existing tests pass.
2. **Introduce `WindowRegistry`** with one window. Route person commands through it. No second
   window yet.
3. **Add `cmd.newWindow`** and the menu item. The second window gets its own controller over the
   shared workspace.
4. **Route agent calls** through the registry and add the cross-window tests.
5. **Persist/restore** the window set and key window.
6. **Delete the singleton assumptions** and any `NSApp.keyWindow` fallback that remains.

## 9. Risks

| Risk | Mitigation |
|---|---|
| Two controllers write the workspace concurrently | One shared `WorkspaceStore`, one save path; controllers mutate through it, never around it. |
| An agent call names a tab whose window closed | Registry removes the session before releasing; resolution returns `noSuchItem`. |
| Undo applies to the wrong window | Undo entries carry `WindowID`; applying to a closed window is a no-op with a visible note. |
| Full screen targets the wrong window | Already fixed for one window by using `hostWindow`; the regression test runs with two. |
| Window count regressions (the old full-screen bug) | The `FullScreenSmoke` assertion is `1/1/1` per window and total count is asserted separately. |

## 10. What this note does not decide

- Whether a new window opens with a new empty space or a copy of the current one. That is a product
  choice for the same decision record; the recommended default is a new empty space in the same
  profile.
- Whether tabs can be dragged between windows. The model can express it (move the item to a space
  in the other window), but it is not part of E1's acceptance.
- Any App Store or sandbox implication. DEC-1 owns that.
