# CrabScape in Blood

This is the desktop browser, CLI and local MCP server written in [Blood](https://github.com/anomalyco/blood).
The workspace manifest is at the repository root ([workspace.blood](../workspace.blood)).
It uses our [Blood Native Kit fork](https://github.com/wra-sol/native-kit) for
embedded background WebKit — no Chromium/CEF. The fork adds `preview_text`,
`preview_zoom`, `preview_stop` and richer snapshot elements. The native-kit
runtime packages are vendored under `blood/native-kit` (MIT, pinned commit; see
its README).

| Package | Path | Responsibility |
|---|---|---|
| `crab-protocol` | `blood/protocol` | Stable IDs, session grants/capabilities (including `use:media`), 78-tool catalogue (74 agent tools + 4 native media tools), MCP revision negotiation. |
| `crab-state` | `blood/state` | Workspace v7 model, pane layout tree, profiles/spaces/tabs/folders transitions, history, bookmarks, downloads, settings, omnibox, atomic JSON stores. |
| `crab-agent` | `blood/agent` | Policy engine, grant/session registry, MCP wire serialisation, digest-only audit, reading projections and validation. |
| `crab-browser` | `blood/browser` | Native WebKit adapter over `kit.call` (`preview_*`): background tabs, navigation/stop, zoom, enriched snapshots/locators, actions, evaluate, capture, bounded page text and history metadata. |
| `crab-ui` | `blood/ui` | AppKit workspace and window controllers: sidebar with drag-reorder tabs, inset selection pill, ellipsis cells, profile/space management menu with session-only private space, tab rename/pin/close context menu, SF-Symbol toolbar with reserved availability, loading/error status pills, bookmark star, Find bar, interactive profile-scoped Library (History/Bookmarks/Downloads/Work/Saved with search/open/restore/remove/clear, live download progress/Cancel/Reveal, work review and session-only Check Result observations), page-chat context strip with Share Page chooser/stale/remove, page-thread panel with unread tab badge and cancel controls, chat Save/Stop Saving with autosaved drafts, site permission sheets and per-profile site memory, shell-control socket with `--agent-ui`, rounded split panes with active-pane outline, Split Right/Down in File menu/context menu, Handoff/Cookies, responsive Agent chat pane, and modal approval prompt. |
| `crab-app` | `blood/app` | Own-tab provider with all catalogue tools, policy/audit/approval parking, CLI (`crab`), workspace persistence, local MCP transports, browser notifications and diagnostics. |
| native-kit | `blood/native-kit` | Vendored CrabScape fork of `contract`, `web`, `media`, `registry` and `kit` runtime packages (Objective-C/WebKit host behind Blood FFI). |

## Build and run

Use Blood 0.0.22, macOS 15 or later on Apple Silicon, and Xcode Command
Line Tools 16+. Run WebKit page operations and browser tests in a logged-in
graphical session. From the repository root:

```sh
blood pkg lock
blood check
blood test
blood lint
blood build crab.app.main -o ./crab
blood/check-native.sh ./crab
```

[Blood CI](../.github/workflows/blood.yml) runs these checks on Apple Silicon
with the pinned compiler and `package.lock`. The native checks use a temporary
support folder, simulated Keychain entries and real AppKit field editors.
The full run assembles a disposable app bundle, checks its Apple Silicon
executable and WebKit linkage, and runs the CLI and MCP tests from that bundle.
They intercept window ordering in the test process, so testing a background
request never requires bringing a browser window forward.

Use `BLOOD_JOBS=1 blood test` to match macOS CI. Blood 0.0.22 then runs
native cases one at a time, keeping concurrent WebKit launches from competing
with short observation deadlines. The tests and product time limits are unchanged.

`blood test` exercises real background WebKit tabs using `about:blank`.
`blood build` produces one executable for the window, CLI and MCP transports.
[The entry point](app/main.blood) provides both `kit.Native` and `crab.ui.Ui`.
Their [runtime](native-kit/runtime/package.blood) and [UI](ui/package.blood)
manifests supply macOS link targets only. Even a background page creates
an `NSApplication` and a `WKWebView` in the [native host](native-kit/runtime/native/web.m).
For a Linux VM, see the [current service](../rust/crab-headless/README.md)
and the [opt-in WPE WebKit build](../docs/wpe-headless.md).

```sh
./crab --support /tmp/crab-support init
./crab --support /tmp/crab-support state
./crab --support /tmp/crab-support open https://example.com
./crab --support /tmp/crab-support fetch https://example.com
./crab --support /tmp/crab-support capabilities
./crab --support /tmp/crab-support tool open_tab '{"url":"https://example.com"}'
./crab --support /tmp/crab-support tool navigate '{"tab_id":"si_agent","url":"file:///tmp/a"}' --ask
./crab --support /tmp/crab-support ui https://example.com
# in another terminal; use Agent → Review Question… in the browser:
./crab --support /tmp/crab-support tool ask_user '{"question":"Which trip?","timeout_ms":60000}' --person
./crab --support /tmp/crab-support serve --socket /tmp/crab.sock
./crab --support /tmp/crab-support serve --tcp 127.0.0.1:0 --token-file /abs/token
./crab --support /tmp/crab-support serve --http
./crab --support /tmp/crab-support doctor --json
./crab --support /tmp/crab-support mcp
./crab --support /tmp/crab-support mcp --person
./crab --support /tmp/crab-support serve --socket /tmp/crab.sock --person
```

Default support directory: `$CRAB_SUPPORT_DIR` or `$HOME/.crab-blood`.
Workspace, history, audit (JSONL, content-free SHA-256 digests) and settings live
there. `workspace.json` uses the v7 envelope; unsupported schema versions are
refused before decoding.

The [`capabilities` response](app/provider.blood) filters the catalogue by
the caller's grant. For example, the default CLI grant currently returns 70
tools. `crab tool capabilities '{}' --person` returns 78 and opts into
the person channel. An MCP client should call `capabilities` on its own
connection to discover its actual permissions.

## Browser lock

Choose **CrabScape → Account & Security… → Require Mac authentication**.
Confirm with Touch ID if available or use your Mac login password. macOS
handles the check. CrabScape never receives your Mac password or biometric
data. Turning protection off requires a fresh check. It starts off for a new
workspace; enabling it applies to every window and profile in this support
folder, including private windows.

**Lock CrabScape** (⌥⌘L), system or display sleep, and switching users hide
the windows, suspend playback, stop camera and microphone capture, cancel
pending site requests and end agent sessions. After launch or wake, choose
**Unlock** to start verification. Cancellation leaves the workspace locked.
You can quit from the lock window. Reconnect agents and explicitly share
tabs again after unlocking.

The empty, private `browser-lock` file is separate from browser preferences.
While the UI is unlocked it holds an exclusive lease on this file as well
as `ui.lock`. The OS releases both on process exit. CLI and MCP access to
a protected workspace requires the live, unlocked UI. A damaged marker blocks
access; resetting preferences does not disable protection. This is a privacy
control for CrabScape. It does not encrypt the support directory or isolate
files from other programs running as your macOS user.

For website sessions, Google OAuth client setup, passkey availability and
agent credentials, see [Signing in with CrabScape](SIGN-IN.md).

### Website data

Open **Settings → Website Data…** to find a domain and clear its cookies,
cache and local storage. Clear the search for **Remove All…**. The sheet
names the current profile and asks for confirmation. Private profiles show
only their open tabs. Older workspaces with shared storage IDs can
[separate their profiles](SIGN-IN.md#separate-older-profiles) without
deleting the old sessions or saved logins.

Choose **View → Cookies…** to see which cookies the profile holds. Search by
domain or cookie name. The list shows Secure and HttpOnly flags and the
expiry date or **Session**. It omits values and paths. To clear a site's
data, switch to **Websites** and review the removal there.

### Page requests and focus

Launch and restoration leave the foreground application alone. Click a browser
window to use it. A page asking for a decision marks its tab and the toolbar.
Choose **View → Review Page Requests…** (⌥⌘R) or the sidebar button. If several
requests are waiting in this space, choose one by type and origin. A page
may pause its script while you work elsewhere. Reviewing a request opens a
sheet in that window; it does not select the requesting tab or open the next
request. Finish composing text before opening a review. If another window
is active when the sheet returns its answer, the request is cancelled.
Agent approvals also wait for you to choose **Review** each time.

If you switch windows or resume typing while a command is pending, a late
reply leaves your current tab, selection and draft alone. Leaving the
address bar hides its suggestions without cancelling the edit. Work that
arrives while the browser is in the background stays unread.
Errors stay in the window where you acted. A failed save or a late page
reply won’t interrupt another window with an alert or a sound.
Naming a tab, space or profile opens a sheet in its own window. If the
document changes during a tab rename, the new page keeps its title.

WebKit alerts, confirmations, prompts, leave-page questions, file choices,
HTTP authentication and new site permission decisions use this flow. For
website sign-in, check the origin before entering credentials. The browser
warns about insecure connections and submits credentials to WebKit for that
challenge only. Changing documents, stopping, closing or locking cancels
stale requests. A website's own HTML overlays and system-owned dialogs,
including authentication you start, follow the site's or macOS's behavior.

### Reviewed attachments

Use **Share with Agent** on a highlight or a page element. Up to four
items (16,000 UTF-8 bytes of text combined) can be reviewed and removed
individually. **Send as Text** shares just the highlighted passages;
**Send as Element** shares a frozen description of each target with a
non-actionable ID and viewport CSS box. The context includes the site
origin. The private URL path, query, form values, HTML and any unrelated
attached pages stay out of these requests. A note is optional.

Switching windows, moving the text selection or typing before a page read
finishes cancels that read. Choose **Share with Agent** or **Review Excerpt…**
again when you’re ready. Only the open review can send its contents.

**Close** or **Escape** keeps staged attachments and your note in this
tab. Open **Agent → Review Attachments…** to continue. Changing the preview
keeps your place in the note. If the page changes, Send turns off, old
excerpts and the recipient are cleared, and a Snip needs to be retaken.
The attachment row’s remove button clears attachments first. If you wrote
a separate attachment note, you can remove it next. It stays in memory.
For a saved conversation, Chat also saves the text in its message field.

**Snip** (⇧⌘S) freezes the active web view. Drag, or press D for **Capture
details**. Space selects the viewport, arrows move the region, Shift+arrows
resize it, and Option changes the step to ten points. C/P/A/B/R select crop,
pen, arrow, box and redaction. Use ⌘Z to undo a mark, Return to preview and
Escape to cancel. While you type in another field, that field keeps Return
and ⌘Z. Locking the browser cancels an open capture.

### Ask about a Snip

1. Preview the crop, then choose **Attach to Chat**. In Chat, the thumbnail
   and pixel dimensions appear above the message field. Add a question, or
   leave it blank to send just the image. You can retake or remove it here.
   If Chat shows **Connect…**, set up a connection and choose **Return to
   Snip…**.
2. Choose **Review Snip…**, click the thumbnail, or use **Agent → Review
   Attachments…**. Check the image, site and note. Click the image to
   enlarge it. With the Agent pane hidden or **Work** selected, attaching
   opens the review directly and keeps your layout.
3. Choose the live agent in the review, then **Send** (⌘Return). Only the
   previewed attachments, note and site origin go to that connection.
   **Close** keeps the draft. If the page changes, use **Retake Snip**.
   If the connection ends before you send, choose a recipient again.

Chat shows **Waiting for reply** with the recipient’s name, then identifies
who answered. If the agent disconnects or the request expires, the original
request shows what happened. CrabScape never resends the image automatically.

Sending a Snip gives the agent no control over the tab. To include text
alongside the image, add a highlight or element. Pages added with **Attach
Page…** stay separate from this request.

![An annotated ferry schedule in Chat, the recipient review, and Atlas’s answer](../docs/screenshots/snip-chat.png)

*These screenshots use a sample timetable and a scripted reply.*

An authenticated recipient pulls the same addressed turn through MCP.
`image_turn_id` associates one PNG content block with a waiting turn;
`context.snip` records its dimensions and byte count. Pixels are temporary,
limited to 1,440 px on the longest side and 384 KiB. They stay out of chat
history, saved conversations and notifications. See the
[delivery and retention contract](../.plan/hex-snippets.md#bloodscape-delivery-contract).

### Local MCP transports

Use `crab mcp` for one stdio client. `crab serve` opens a private Unix
socket and a separate `.read` observer socket, both mode 0600. The Unix
and loopback TCP line protocols accept `--token-file`; when configured,
send `AUTH <token>` as the first line. Prefer Unix on a shared Mac. TCP
without a token allows any local process to connect. Remote binds are refused.

`crab serve --http` opts into `127.0.0.1` on a kernel-assigned port. With a
terminal attached it shows a fresh 256-bit bearer once. For a noninteractive
launch, supply `--token-file FILE` (0600, at least 32 printable non-space
ASCII characters). Use a random token. `CRAB_AGENT_HTTP=1` opts into HTTP
when no transport was specified. `CRAB_AGENT_HTTP_TOKEN` is a shell-test
override; process environments may be visible to other tools.

1. Send `POST /mcp` with `Authorization: Bearer …`, `Content-Type:
   application/json` and a JSON-RPC `initialize` request. Retain the returned
   `Mcp-Session-Id` header separately from the public session ID.
2. Include both authorization and session headers on subsequent requests.
   Use `GET /mcp` for one SSE stream alongside your POST requests. Each
   `event: message` carries one JSON-RPC notification. `DELETE /mcp` ends
   the session and closes its stream. Each request uses its own connection.
3. `GET /healthz` returns an empty 200. All requests require a loopback
   Host with the actual port. Only absent or `null` Origin is accepted.
   No CORS or cookie headers are sent.

Stdio and line sockets receive newline-delimited notifications after
initialization. The `notifications/crab/` methods include `tab_created`,
`tab_closed`, `space_changed`, `navigation_started`, `navigation_finished`,
`title_changed`, `load_failed` (with `blocked`), `download_started` and
`agent_action_completed`. Each host reports its own Agent-profile activity.
Shared personal pages stay out of this stream. Treat `pageContent` values
as untrusted data. Offscreen Agent downloads go in `<support>/Agent Downloads`.
An addressed person-turn notice contains only the turn ID. Notices are
best-effort, with a bounded queue and no replay; read current state on reconnect.

The private `agent-surface.json` lists listeners; `agent-status.json` lists
clients, capacities and peer metadata. Both omit authorization and HTTP
session keys. Legacy `blood-agent.json` and `tcp.json` remain available.
`crab doctor [--json]` inspects these without connecting. Exit codes: 0
healthy, 1 absent, 2 paused/unavailable/full, 3 missing or stale status.
`crab doctor --reclaim` requests a verified Unix or stdio disconnect from
the host, without signalling processes. Select `--pid PID` or `--all` for
multiple writers; `--yes` is required without a terminal. End HTTP or TCP
access in Agent Sessions.

Limits per listener: four writers, four independent Unix observers and
one extra Unix slot for `crab exec`, `crab run` or `crab tools`. HTTP has
four sessions. Each session gets 60 requests/second, burst 120. Handshakes
expire after ten seconds. HTTP sessions expire after 30 idle minutes; line
and stdio sessions have no default idle deadline. Set `CRAB_IDLE_TIMEOUT`
to 1–604800 seconds to override. Waiting for a person is exempt.

With the browser open, a confirmation-required call waits for the
person in **Agent → Review Request…**. The client receives its original RPC
response after the decision. Without a browser, it gets
`confirmation_required` with `target: approval:<id>`. A client can list its
own requests (`crab/approvals/list`) and withdraw one
(`crab/approvals/resolve`, `decision: deny`). Only the person can authorize a
call. Use `crab tool --ask` for an interactive single-shot CLI decision.

### Agent Sessions

The sidebar shows the agent name, connection count and any requests waiting.
Open **Agent → Agent Sessions…** (⇧⌘J) to inspect the client, session ID and
grant. The latest 20 calls across the active session period show local time,
outcome and tool name. The feed omits arguments, selectors and page contents.
Select text or scroll down to hold your place as new calls arrive. Choose
**Show Latest** to catch up, or clear the selection and scroll to the top.
The Dock badge counts requests. Reviewing a request shows the agent and
session, tool, origin, title when available, reason and time remaining.

- **Allow Once** and **Deny** (Escape) decide just this call. For a saved
  login, choose **Allow Once** explicitly. Pressing Return won’t approve a
  fill. Closing the connection or replacing the request cancels that review.
  Requests expire after 120 seconds.
- **Allow for This Session** is available only for an eligible origin and
  ends at disconnect. For `file://` this covers local files. Sensitive
  page actions and saved logins always require a fresh decision.
- **Pause Agents** cancels pending requests, hides server discovery, closes
  socket clients, suspends stdio access, and clears the visible activity.
  **Resume Agents** restores the listener and existing stdio grants. Read the
  shared page again before acting.
- **End Sessions…** asks for confirmation in the window where you chose it.
  Confirming revokes the current launches, releases their tabs and stops
  sharing. Start a new `crab mcp` or `crab serve` process to reconnect.
  The separate `crab cooperate pause` only pauses shared-tab access.

A client with `--person` can ask a question while other clients keep working.
Call `ask_user`, `request_permission`, `get_person_turns` and `fill_secret`
individually, outside `run`. Reading a person's request directly keeps the
reviewed text and any attached image together in the same reply.

## What was ported

- **State model** from `rust/crab-state`: IDs, v7 document envelope, profiles,
  spaces, panes, recursive split layout operations, tabs/folders/pin/archive,
  history/bookmarks/downloads search, settings validation, omnibox and stores.
- **Agent surface** from `rust/crab-protocol`/`rust/crab-agent`: catalogue,
  capabilities, grants, policy evaluation order, session registry, audit digests
  and redaction, revision-gated MCP wire results, profile-scoped reads, draft
  validation and approval parking.
- **Own-tab provider**: reads + capabilities + open/navigate/close, page text,
  element handles, click/fill/press_key/select_option/scroll/scroll_into_view,
  DOM outline, console/frames/wait/history, screenshots (inline/file/downscaled),
  tables, grep, form field read/write/check, point clicks, file staging, page
  waits, tabs/splits/pin/move/pane-width/restore/bulk-close, plus the four native
  media tools. All 78 catalogue descriptors have a dispatch path.
- **Native surfaces**: background WKWebView tabs, AppKit window + address bar,
  NSAlert approval prompt, tab-bound JS dialogs/file-chooser/HTTP-auth surfaces,
  Local MCP over stdio, Unix, loopback TCP and authenticated HTTP/SSE, with a read-only Unix observer socket and private discovery files.
- **Work review**: `submit_work` can start with `drafted`, continue through
  `running` and finish at `readyForReview` (the default for a new result).
  The sidebar displays a quiet, count-only notice. **Agent → Dismiss Agent
  Alert** acknowledges the current claims. Choose **Work** in the Agent pane
  to read a claim, approve it, ask for changes or discard it. **Library → Work**
  adds search, completed results and local page checks. **Thread → Keep Reply…**
  keeps a question title and reply in Work without copying the page excerpt.
  Marking work done hides it until **Show completed** is checked. A verdict
  saves immediately and is rejected if the displayed claim changed.
  `crab work review ID approve|changes|discard|done --revision N [--note TEXT]`
  uses the same transaction. `list_work` returns only that connection’s
  results; follow its signed cursor to continue the snapshot. Use the returned
  `revision` as `expected_revision` on updates. After disconnect, unfinished
  running work becomes a stalled draft.
- **Check Result…** reads up to five referenced pages already open in the
  window. An optional phrase check reports matches in captured text. Page
  changes mark the capture historical; a new claim invalidates it. Verdicts
  retain checks of an unchanged claim. The observation stays in this UI
  session. Private pages and private work cannot be checked.
- **Private work**: when a private request is selected, work belongs to that
  page and can be reviewed only from its private tab. Closing the tab discards
  the work and verdicts. Private results, notes and ids stay off disk.
- **Saved conversations**: opt-in local `conversations.json` schema v1
  (100 threads / 100 requests / 16 MiB encoded, 0600 atomic writes). The chat
  menu’s **Save Conversation** archives the active nonprivate page thread; **Stop Saving Conversation**
  removes its archive entry while keeping the live thread and draft. Draft edits
  and new replies autosave independently for each tab. In Library → **Saved**,
  **Restore** (or double-click) fills in missing history and an unused draft
  without switching tabs. A closed tab or a conflicting draft opens the full,
  selectable transcript. Restoring leaves live requests alone. Archived
  questions have no recipient or page access, and waiting questions return as
  `disconnected`. Private profiles and conversations are
  never saved. Corrupt or newer-schema archives are preserved byte-for-byte as
  `conversations.recovery-<n>.json` (0600) and never overwritten.
  `crab conversations [list|show ID|stop ID]` inspects or stops saving entries.
- **Site permissions**: WebKit asks you before granting a site camera,
  microphone or location access (location requires macOS 27 or later).
  Allow or Deny applies to this origin and permission. Uncheck **Remember**
  to decide once. Cancel denies this request and saves nothing. The toolbar
  shows the last browser decision for 30 seconds; macOS can still refuse
  device access. Choose that control or **Settings → Site Permissions…** to
  inspect one profile, forget a decision or clear the displayed decisions.
  Confirm in the same panel. A change to the profile or the displayed list
  cancels that review.
  Reload the page to ask again. Clearing leaves macOS privacy settings alone.
- Saved decisions use a profile UUID, origin (including non-default port)
  and permission kind. The browser locks and atomically replaces
  `web-permissions.json` (0600), preserves corrupt data before recovery and
  leaves future versions alone. Private decisions live only in memory.
  `get_surfaces` reports a blocking, person-owned `permission` while the
  request is pending, including in offscreen tabs. An agent can cancel it
  without remembering a choice. A `permission_notice` reports the recent
  decision without blocking or disclosing coordinates or device input.
- **Shell control without focus**: `crab ui --agent-ui` (or `CRAB_AGENT_UI=1` /
  `CRAB_RUST_AGENT_UI=1`) opens `<support>/shell-control.sock` (mode 0600).
  Newline-delimited JSON ops are applied on the UI loop and answered with the
  shell snapshot (`active_tab`, `tabs`, `panes`, `layout`, `url`, `address`,
  `sidebar_collapsed`, `ok`, `op`, optional `notice`): `state`, `navigate`,
  `new_tab`, `select_tab`, `close_tab`, `split`, `rotate_panes`,
  `equalize_panes`, `resize_split`, `focus_page`, `move_tab`,
  `move_tab_beside`, `toggle_sidebar`, `open_settings`, `quit`.
  Compatible with `scripts/shell-control.py` argument aliases. Check `ok`
  before proceeding. Edits are refused while CrabScape is active, during
  protected editing or review, and on minimized target windows. Finish any
  address, Settings or agent setup edits first. An unsent chat message,
  attachment, detected website edit or pending request protects its tab from navigation,
  closure and quit, even after you switch tabs or spaces.
  `move_tab` and `close_tab` can target a background tab without selecting
  or loading it. `navigate` accepts an optional `tab_id` to check that the expected
  tab is still selected. The shell never turns input into a search.
  Every reply omits drafts and sign-in URLs. A private space reports
  `private: true` and keeps its tab IDs and layout, with URLs, titles and
  the space name left blank. `review_request` directs the person to the
  Agent menu. Locking closes the socket.
- **Explicit tab cooperation (decision B)**: connect a writer, then use the
  tab menu’s **Share with Agent Session…** on a loaded, nonprivate HTTP(S)
  page. Check the origin and session in that window before choosing **Share**.
  **Hand Back** can include a note for that same session. Changing pages,
  profiles, sessions or grants during review cancels the operation. A busy
  store leaves access unchanged. You can review the tab again when ready.
  The sidebar shows the generation and **Shared**, **Your turn**, **Handback**
  or **Paused**. Hover for the session, origin and handback note. **Take Over
  Tab** suspends access until handback; **Stop Sharing** ends the grant.
  The CLI offers `crab cooperate list|share|takeover|handback|stop|pause|resume`.
  `share TAB_ID SESSION_ID` uses a live writer ID from `agent-sessions.json`.
  A CLI share uses the saved tab address; the native menu uses the live page.
  Both require a connected writer with page access. Pausing twice leaves
  access paused. If the list of grants changes while the tab menu is open,
  reopen the menu before resuming.
- `get_cooperation` exposes Agent-space tabs and only the personal tabs shared
  with the caller. Its `authority` fields are `state`, `reason`, `can_read`,
  `can_write` and `needs_fresh_read`. A handback note belongs to its recipient.
  The states are `owned`, `shared`, `person`, `unclaimed` and `other-session`.
  A disconnected writer leaves its own tabs `unclaimed`. The next successful
  authorized write claims one. Reads, failed writes and observer calls do not.
- The authenticated local `agent-tab.sock` and `agent-tab.token` (0600) route
  page calls to WebKit in the UI process. Each call is bound to the live tab,
  exact origin, profile, session and generation. A reload at the same URL or a
  change of address within a page invalidates previous reads and approvals.
  Read the page again after sharing, handback, resume or navigation. A wait can
  follow an approved navigation within the origin; it cannot authorize a write.
  Crossing origins, stopping a share or disconnecting ends access.
- **Working beside an agent:** reads can continue while you type. Actions on
  a visible tab return `person_busy` while its window is active or you have
  an editor or review open. Unsent chat messages, attachments and unfinished
  addresses protect the shared tab even after you switch away. The same
  applies to detected website edits, including edits in a frame.
  A focused web form or selected text also
  blocks editing and navigation. A background tab stays in the background.
  Shared clicks and text entry address elements without taking keyboard
  focus; `press_key` requires an agent-owned tab. For a tall shared page,
  `screenshot` captures the viewport and reports `is_truncated` when a full
  page was requested. Sharing excludes prior documents’ console messages,
  network logs, tab organization, credentials, cookie export and other tabs.
- **CLI utilities**: `crab settings [get|reset|set KEY VALUE]` manages
  `settings.json` (search template, default zoom, download directory, session
  restore). **Settings…** (`⌘,`) reads the same file. **Save** writes the
  four preferences immediately, preserving window positions. If another
  window or CLI command has changed them, your draft stays open. Copy any
  edits you want to keep, then reopen Settings to review the saved values.
  A new download folder applies to future transfers in open tabs. The default
  zoom applies to new pages without changing the page you’re reading.
  `crab setup [--client codex|claude|cursor|generic] [--questions]`
  prints copy-only MCP client configuration for the current support directory.

## Connect an agent

Choose **Agent → Connect an Agent…** or open it from **Agent Sessions**.
Select Codex, Claude Desktop, Cursor or another local MCP client. Preview the
configuration, copy it, merge the server entry at the location shown, then
restart the client. Cursor also offers a copyable installation link that
requires confirmation in Cursor. CrabScape never writes client settings.

The panel uses the running executable and the absolute support path. The CLI
equivalent is `crab setup --client codex --questions`. The CLI alone accepts
`CRAB_BIN` as an absolute executable-file override. Omitting `--questions`
retains the default grant. `mcp --questions` grants Agent-tab reading and
actions plus questions, without granting credential, file-upload or media
access. The [client skill](../skills/crab/SKILL.md) describes the protocol
and is checked against the tool catalogue in both directions.

Choose the **live session** separately. A client name is self-reported.
**Request delivery** means a question-capable transport is available
(for HTTP, an active `GET /mcp` stream). The client still has to handle
notifications. **Reply accepted** records a successful answer for this
session during the current browser run. Reconnecting requires a new choice.

Open a page and choose **Review Excerpt…**. Review the question, actual
selection or excerpt, attachments and recipient before **Send Request**
(`⌘Return`). **Close** sends nothing. Edits to a first question stay in
the field you started from. The setup question and chosen connection stay
with their tab in memory, even when you close the panel or move the tab to
another window. If a Snip is waiting, choose **Return to Snip…**. Select
its recipient in the attachment review. Connecting, copying or receiving a
reply never opens setup or shares a tab.

## Reading and working in one window

Use the left and right sidebar icons, **View** or **Command Palette** (⌘K).
The commands say **Show** or **Hide** according to what is on screen.

- **Sidebar** (⌥⌘S) and **Agent** (⌥⌘A) remember your choices per regular
  window. Below 1,150 pt, the last pane you opened takes the available space.
  Widening the window restores a pane that gave way. A pane you deliberately
  hid stays hidden. Finish composing marked text before changing panes.
- In a split, **Hide Other Panes** (⌥⌘\) fills the page area with the current
  document. **Restore Layout** uses the same shortcut. Both documents stay
  open. Create splits from File or a tab’s context menu.
- **More** offers cookies (⇧⌘K), website data, **Open in Sheet…** (⇧⌘U),
  zoom and Library commands. **Agent Sessions** (⇧⌘J) stays available even
  when both sides are hidden. The claw marks **Snip** (⇧⌘S).
- In **Agent**, choose **Chat** to ask about the current page or **Work** to
  inspect results. **Review Work…** offers actions for the selected result
  and **Open in Library…**. Both use the result you selected when opening
  the menu. If it changes, reopen the menu to review the new revision.
  Switching views keeps the draft and reading position.

The standalone build embeds the crab-over-globe mark from the tracked icon set.
Build from the repository root. See [local bundle setup](SIGN-IN.md) for the
matching macOS icon. Private start pages use the purple hand.

## Person channel and chat pane

At any window width, choose **Agent → Review Question…** (⌥⌘Y) to inspect
a waiting question for the current tab or a general question in regular chat.
Check the session ID and any requested capability above the agent’s message.
Review opens with your draft answer when one is available. Sending the
same answer clears it from Chat. Sending different text leaves the
original draft in place.

- **Send Answer** returns your text. Typing “Cancel” is still an answer.
  **Dismiss Question** returns `decision: "cancelled"`, `reason: "person_cancelled"`
  and `answer: null`. **Later** (Esc) leaves the question open until it expires.
- A capability request offers **Approve**, **Decline** and **Cancel**.
  Cancel returns `granted: false` with `reason: "person_cancelled"`.
- A question closed in another window, withdrawn or expired cannot receive an
  answer. Open Review Question again to inspect the next request.

**Connect…** opens setup when no agent can receive questions, including when
only read-only sessions are connected. **Sessions…** opens Agent Sessions
when access is paused. Both keep your draft. Neither sends it or grants access.
Pressing Return in the draft leaves these panels closed. Connecting later
doesn't open review or send the draft.

When you start typing an answer to a waiting question, **Reply** sends it
directly to the asking session. It includes no page content. With an empty
field, **Review Question…** opens the question. **Review Permission…** opens
a separate decision about access. If a question closes, clear its draft
to start another message.

If a question arrives while you’re writing about a Snip, your note stays
with the image. If you had already started an answer when you attached the
Snip, that answer stays separate. Use ⌥⌘Y to answer the question and
**Review Snip…** to check the image and its own note.

To ask about the page itself, type a question and choose **Review Request…**.
Return opens the page review or sends a direct **Reply** when that’s the
current action. Shift-Return inserts a line break. In page review you can
check the exact selection or rendered excerpt, any attached pages and the
recipient.
**Send Request** authorizes just that snapshot for one live connection.
The popover rejects a changed document, recipient or attachment.
The recipient gets a local `notifications/crab/person_turn` carrying only
`{turn_id}`. Call `select_page_session(turn_id: …)` before `get_person_turns`,
then `answer_turn`. A page or tab selector requires separate tab access.
Unselected calls report `no_page_session`; other agents cannot discover the
request from its id or from a chat on the same tab. Pulls prioritize new
requests, return at most six, and do not extend the five-minute deadline.

The UI and provider coordinate updates to `page-sessions.json` with a sibling
lock and private atomic writes. Private chats, their questions, attachments and
replies use the authenticated local socket in memory. Closing the private tab
discards the thread. The recipient can retain any content you choose to send.
Chat menu → **Page Thread…** → **Follow Up…** opens an editable preview beside the reply
with the original excerpt and recipient. The thread stays open. A changed
answer, document or connection invalidates the preview before sending.
Select text in the latest reply and choose **Revise Selection…** to request an
exact replacement; the browser preserves the rest and retains the prior reply.
**Page Thread…** in the Chat or tab menu opens the active page's `ps_…` thread with each turn's
state, question, captured context, reply, source quotes and revision metadata.
Answered turns not yet seen add a `• N` badge to the sidebar tab; opening the
thread marks them seen. Waiting requests can be cancelled from **Cancel
Request…**; cancellation sets state `cancelled`, rejects late `answer_turn`
calls, appends a local chat activity event and a person-initiated `person_turn`
audit row (digest only), and autosaves saved conversations. The chat pane's **Attach Page…**
chooser (and tab menu) attaches an explicit snapshot of an open page to the
active page chat; the context strip lists the own page and shares, marks them
**From the previous page** after navigation or reload, and removes them on
request. Persistent shares live in `page-sessions.json`; private-profile shares
stay in memory; cross-profile sharing is refused. Person audit rows record
`person_turn`, `share_page_context`, `remove_page_context` and
`invalidate_page_context` with page-session/tab ids and digests only.
`report_activity` and `send_feedback` appear in the nonprivate chat log. Work claims are shown in the inbox.
`request_permission` asks the person through the same channel and returns an
approve/decline/cancel decision; an approval extends that session's grant in
memory. `fill_secret` also requires approval for each individual fill. It
uses a fresh handle to an editable password field in an Agent tab's top
document. `crab credentials set` requires `--password-stdin`; `list` prints
only origin and username. [Keychain setup and limits](SIGN-IN.md#save-a-login-for-an-agent)
cover profile scope and builds that can enforce `--user-presence`. The default
CLI/MCP grant omits `ask:user` and `use:secret`; `--person` opts in for
`crab tool`, `crab mcp` and `crab serve`.

Both prompts require `ask:user` and accept `timeout_ms` from 1 to 120,000
(default 60,000). Regular questions use local chat and a one-use reply file.
A selected private conversation uses the local browser socket and keeps the
question and answer in memory. Replies are limited to 262,144 UTF-8 bytes.
`ask_user` returns `decision: "answered"` with the reply, or `"cancelled"`
with `answer: null`. `options` is a JSON-encoded array of suggested strings.
The question and encoded options each have an 8,000-byte limit.

For `request_permission`, **Approve** grants the capability on this connection,
**Decline** returns `declined`, and **Cancel** returns `cancelled` with reason
`person_cancelled`. Only `approved` sets `granted: true`. An existing grant
returns `already_held: true` without prompting. Browser actions that require
review still need a separate decision.

MCP `notifications/cancelled` must match the original request ID in value
and type on the same session. It returns `withdrawn` on the pending prompt.
Other cancellation reasons are `timed_out`, `unavailable`, `paused`,
`stale_authority` and `session_ended`. Disconnect retires the prompt without
a reply. A blocked local socket can delay completion past the deadline;
late answers cannot grant permission.

Authorisations now include the sensitive-site gate (banking/government/webmail
origins force per-action approval even with `act:page`), 120 s approval expiry and
live tab origin/title in approval requests. `get_journal` reads a separate
`journal/<session>.jsonl` (0600 in 0700, 512 KiB per session, pruned on
startup after seven days or beyond 50 sessions). Field edits keep their
target and input byte count. The journal omits form results, dialog contents,
individual keys, selections, conversations, activity notes, feedback and
work submissions. Reading an older journal hides sensitive previews without
rewriting the file. Other tools can record up to 2 KiB of page content per preview.

`run` accepts 1–50 steps. Before the first action it checks the structure,
tool names, profile and grant for every step, including file destinations,
the shape of each `expect` and permission to read the page. A refusal here reports `preflight: true`,
`completed: 0` and the failed step's index. Each step checks its arguments,
live document and authority again when reached. A failure stops the batch.
If a step needs a person’s approval, request it separately. A stopped run
leaves no action queued for later approval. `keep` and `summary_only`
preserve the original results’ provenance and page warnings.

Use `keep` to request just the fields you need. Step data shares a 7 MiB
budget, measured after JSON escaping for both MCP response formats. If
a step's data cannot fit, its receipt says `data_omitted: "response_limit"`.
The run reports `omitted_payloads` and still returns outcomes, errors and
smaller results that fit. Request missing data with a separate read.

**A batch can stop after an action was delivered.** Check `status` and
each step's `outcome` or `error.outcome` before deciding what to do next.
`completed` counts steps with a result, including a failed step. `elapsed_ms`
includes waiting. Earlier changes stay in place if a later step fails.

During a page wait or an `expect` check, MCP keeps the original `run`
request open. Other connections can keep working. To stop the batch, send
`notifications/cancelled` with that request's `requestId`. Cancellation
reports `cancelled` on the waiting step. Disconnecting also stops the batch.
The browser checks the workspace again before continuing and never sends
the waiting step's input a second time.

The total `timeout_ms` (1–120,000; default 60,000) applies between steps and
during page observations. Expiry reports `status: "timed_out"` and, for an
interrupted wait, `run_timeout` on that step. A native operation already in
progress can finish after the deadline. A shorter `wait_for_*` timeout
returns its last observation as usual. To require a match before continuing,
use [an action check](#check-a-result-after-an-action).

The journal records one row per run with the attempted steps, including
the refusal that stopped it. The audit keeps a separate digest for each
decision and marks a stopped run as failed. Both include refusals when
rechecking a shared page or a pending approval.
`crab audit` shows the latest 20 decisions, newest first, reading up to
512 KiB from the end of the append-only log.

Pending decisions and batches keep their original privacy restrictions.
After switching from a private conversation to a regular one, start a new
call to post a message or submit work there. Activity and feedback receipts
distinguish saving the record (`stored`) from posting it to chat (`posted`).
A question that cannot reach chat fails immediately.

Page-content results carry
`injection_signal` and envelopes carry `provenanceClasses`. File output from
`screenshot`/`grep_page` goes to `<support>/agent-out/<session>/` (0700/0600)
and `upload_file` accepts the inbox or the session's own out-dir up to 1 MiB.
`select_option` matches labels/values and supports multi-select `accumulate`.
See [RECONCILIATION.md](RECONCILIATION.md) for the full docs/ADRs gap audit.

## Windows and tabs

**File → New Window** (⌘N) opens a regular window in the current profile.
Each window has its own tabs, active space, address field, sidebar and panes.
Switching to another profile opens a space in that window. A private space is
session-only. New Window from a private space opens a blank regular window.

Closing a tab, closing a window or quitting asks before discarding an
unfinished address, unsaved message, attachment draft or setup question.
The same sheet covers affected downloads, pending leave-page decisions and
unsaved Settings changes. **Cancel** keeps the work open. The sheet names
what could be lost without showing private text. If the work changes,
close again to review it. A saved conversation needs no warning when its
exact draft is already on disk.

Before deleting a profile, finish editing or close its affected tabs,
including tabs in other spaces. If the tabs or edits change during
confirmation or the Google account lookup, review the profile again.

After typing in a website’s text field, text area or editable document,
CrabScape can also warn before Back, Forward, Reload, opening an address,
closing or quitting. **Stay** keeps the page open. Opening a Library item
uses a background tab while you edit. The warning tracks edits in memory
without copying field values. A completed form reset clears that form’s
warning. A cancelled submission or failed load leaves the warning in place.

**Save important work on the website.** The browser can’t tell whether a
site has autosaved. It skips recognized search and credential fields,
can miss custom editors and leaves the site’s own links and submissions to
WebKit. WebKit doesn’t guarantee a leave-page question on tab close.

- **⌘T** opens a tab. **⌘W** closes the selected tab; closing a window’s
  last tab closes the window. **⌘⇧T** reopens a tab in the current regular
  space. Up to 25 recently closed tabs per space survive a restart.
- **Control-Tab** and **Control-Shift-Tab** move forward and back in sidebar
  order, wrapping at either end. **⌘1** through **⌘8** select by position;
  **⌘9** selects the last tab. **⇧⌘O** searches open tabs in this space.
- Closing the current tab fills its pane with a nearby loaded page. If all
  the other loaded pages are visible, the pane closes. An unopened tab
  loads only when there’s no live page left in the space.
- **⌘⇧W** closes one window. **⌘⇧N**, **File → Reopen Closed Window** and Dock
  reopen bring back a recently closed window during the same run. The browser
  keeps up to ten such windows, excluding private tabs. Pages reload on reopen.
- Right-click a sidebar tab to pin, rename or close it without switching
  pages. Opening the menu leaves unloaded tabs asleep. You can mute a loaded
  tab or stop sharing it here. Choose **Show Tab** before granting access.
- For a page in another tab, **Show Tab on Right** or **Show Tab Below**
  puts that tab beside the current page, with its history and form edits.
  On the selected tab, **Split Right** and **Split Down** open a new copy
  of the address. Recognized sign-in links open as blank tabs.
- Drag a sidebar tab to another sidebar or pane, drag it out to make a new
  window, or use **Move Tab to Window** in the tab menu. Moves within a regular
  profile keep the running WebKit view, tab ID, draft and sharing state. Private,
  top-app and folder tabs stay in place. Finish any open sheets first.
- **⌘Q** and closing the last window save the workspace and quit. On launch,
  the app restores each regular window, position, sidebar, active space and
  pane tree. Turning off **Restore session on launch** starts on a blank tab.
  Previous tabs remain in the sidebar, and **Reopen Closed Window** can open
  the other saved windows on demand. Only visible panes load at launch.

The address field accepts web addresses and searches. A bare domain or IP
address uses HTTPS, except for loopback and `.local` hosts, which use HTTP.
You can include a port, spaces in a path, or an international domain name.
The CLI accepts the same addresses and `about:blank`. It never turns a
command-line argument into a search. If an older workspace contains an
unsupported address, the tab opens on the start page with a notice.

Leave the address field and it shows the page’s current URL. The pencil
button (**Resume Address Edit**) brings back what you typed, including
your selection. **⌘L** selects the entire draft or, if there’s no draft,
the current address. **Escape** discards the edit. Each draft stays in
memory with its tab until you submit it, discard it or close the tab.
In an empty space, typing in the address field starts a new tab and leaves
any background tabs unloaded.

The 32-view limit on automated browsing doesn’t limit your browser tabs.
Selecting a new tab leaves the other pages and their unsent edits in memory.

**Back** (⌘[) and **Forward** (⌘]) follow WebKit’s history, including
changes within a page that leave the address unchanged. **Reload Page**
(⌘R) reloads normally. **Reload from Origin** (⇧⌘R) asks WebKit to
revalidate with the server. **Stop Loading** (⌘.) also cancels pending
page requests for that tab.

If a new site hasn’t responded, the workspace and shell keep the displayed
page’s address. Stopping the load or losing the connection adds no visit.
After a failure, **Edit Address** selects the failed link so you can correct
it and press Return. Sign-in links stay out of this control. Dismissing an
error leaves the previous page open.

### Links and pop-ups

Clicking a link that requests a new window opens a tab in the same profile.
⌘-click and middle-click leave the current page in front. These background
tabs first load when you select them. Add Shift to bring the new tab forward.
Shift-click alone opens a window in a regular space or a tab in a private
space. The page menu also offers explicit link actions.

If a button tries to open a web address in a script, choose **Review…** in
the **Pop-up blocked** notice to check it. **Open in New Tab** allows just
that request. Changing the source page invalidates the review. Automatic
windows, form replays, non-web destinations and links with embedded passwords
are blocked. WebKit can suppress automatic requests before an alert is possible.
These tabs have no opener and inherit no agent access.

History records a completed visit at its final address, including ordinary
links and redirects. Automatic session restoration, private tabs, cancelled
loads, downloads and failed requests do not add visits.

Only one UI process can own a support directory. Commands such as
`crab new-tab`, `navigate` and `close-tab` edit saved tabs while an unprotected
workspace is closed. If the browser stopped unexpectedly, reopen it first
to recover the latest window changes. `crab state` and `crab tabs` read
the last committed workspace.

With `ui --agent-ui`, the local shell accepts an optional `window_id` on every request;
`state` returns the window IDs and focus. For example:

```sh
uv run --no-project python scripts/shell-control.py --support /tmp/crab-support state
uv run --no-project python scripts/shell-control.py --support /tmp/crab-support new_window
uv run --no-project python scripts/shell-control.py --support /tmp/crab-support --window ws_1 tear_out
```

The socket also accepts `focus_window`, `close_window`, `reopen_window`,
`move_tab_to_window` (`target_window`, optional `item` and `pane_id`) and
`reopen_tab`. An unknown window ID is rejected. A shared page’s pending
approval follows its tab; the first open window presents app-wide approvals.
No additional agent grant is needed to run the browser or granted by opening
a new window.

### Keep a result from an Agent tab

Choose **Agent → Keep Agent Tab…** or open it from Agent Sessions or ⌘K.
Review the full address and the destination space. **Keep in Sidebar** saves
the tab without loading it. **Take Over and Open** also selects it and loads
the page with your profile’s cookies. Both end the agent’s access. If the
address changes during review, reopen the picker and check the new address.
If you move on while a confirmed save finishes, the tab stays in the
original space. Select it there when you’re ready to load it.
The picker accepts HTTP(S) pages without embedded credentials and requires
a saved, nonprivate destination space.

The saved result is an address. Unsaved form state, the Agent profile’s
cookies, document handles, permissions and control do not transfer. You can
share the tab again explicitly. Kept tabs reopen as personal tabs, or go
into Recently Closed when **Restore session on launch** is off.

Unmarked Agent tabs, including pinned tabs and the Agent undo list, live
only while the browser or a connected host keeps the workspace open.
MCP processes share this sidebar state in memory. Each process still runs
its own WebKit documents. The empty `agent-tabs.lock` file tracks their
lifetime. After the last process exits or crashes, a fresh Agent space
starts with one blank tab. Submitted work and saved replies have their own
retention rules.

## Finding a page or a command

On a new tab, press **⌘L** to type a website or a search. Suggestions search
tabs in this space and this profile’s bookmarks and recent history. Equally
good matches prefer tabs, then bookmarks. Arrow
keys select a suggestion. Return with no selection uses the typed address
or sends an encoded query to your chosen search provider. Escape restores
the page address. **⇧⌘O** searches just the tabs in this space.

**Library → History** and **Bookmarks** open the selected website in the
window that opened Library. If you’re editing an address or a message,
**Open in Background** adds a tab without disturbing your draft or selection.
The page loads when you select the tab. Switching profiles closes Library
and clears its search. The shell never receives an unsubmitted address.

Press **⌘D** to add or remove a bookmark. In **Library → Bookmarks**,
select a page and choose **Rename…** to change its label without changing
the address. Other windows in the same profile show the new label.

**⌘K** opens the command palette for the current window. Search by command
or menu name. For equally good matches, frequently used commands rise, with
their weight halving every two weeks. `command-usage.json` stores action
names, counts and timestamps. Private spaces skip that file and offer only
open tabs as address suggestions.

In the command palette or tab search, press **Escape** or repeat the
shortcut to return to your previous control. If you were editing the
address, Find or an unsent message, your selection returns with you.
While you’re composing text, the input method keeps the arrow keys,
Return and Escape. If a command changes while you search, CrabScape
shows the current choices and waits for you to choose again.

- **⌘F** searches as you type. Return and ⇧Return move forward and back.
  Escape closes Find. Each open tab keeps its own query in memory. If the
  page changes while you type, Find keeps your edit and clears the old
  result. Press Return to search the new page.
  WebKit confirms a match. The count estimates non-overlapping occurrences in
  rendered body text, capped at 999+. For framed or very large pages, or when
  a match cannot be counted reliably, the bar reports **Found**.
- Right-click a page to use **Snip**, **Find…**, **Bookmark This Page** or
  **Print…**. Right-click a link for **Open Link in New Tab**. Links stay
  separate from **Share with Agent** attachments.
- Click a playing tab’s speaker to suspend playback. **View → Mute Tab and
  Pause Media** also works before playback begins. WebKit suspends video as
  well as audio. **Unmute Tab** releases that suspension; the page may need a
  fresh Play click. Microphone and camera permissions are unchanged.
- **⌘P** opens the Mac print sheet. **File → Export as PDF…** saves a copy to
  the destination you choose. After you confirm, you can work in another
  window while the PDF finishes. Keep the original page open and unchanged.
  Capture and save errors appear on that page. Downloads and exports from
  private spaces remain on disk. Neither operation is an agent tool.

`get_tab` reports `live.is_muted` and `live.playback_state` for a running
WebKit view. `playing` describes media playback, including silent movies.
`set_muted` requires `act:tabs(own)`, an Agent tab ID and a boolean `muted`.
It cannot change a shared personal tab.

### Wait for what the page needs

`wait_for_navigation` waits for WebKit to stop loading. For finer control,
`wait_for_load_state` accepts `loading`, `settled`, `domcontentloaded` and
`complete`. A page can be interactive while an image is still loading.
`state` reports WebKit's loading flag (`loading` or `settled`), and `met`
answers whether it reached `requested_state`. The last two conditions also
report `ready_state` and `dom_content_loaded` when the document responds.
`get_tab.live.document_title` preserves the page title when the sidebar tab
has a custom name.

- `wait_for_selector` waits for a match with a positive-size box. A hidden
  element can return `matched: true` and `addressable: false` on timeout.
- `wait_for_rows` totals a table's own body rows across all `tbody` sections.
  The header, footer and any nested table are excluded.
- `wait_for_content_quiet` watches child and text mutations for `quiet_ms`
  (50–2,000; default 300). A new document or observed mutation restarts
  the interval. Both the browser and WebKit must observe it in full.
  A quiet DOM can still change later. Use `navigate` with `wait_for: "content_quiet"`
  to start this observation after WebKit finishes navigation.

The last three waits accept `frame_id`. The default budget is 30 seconds
(`timeout_ms`: 1–120,000). Check `timed_out` and `observed` before using
a result. A client can send `notifications/cancelled` with the original
`requestId`. Other sessions keep running between observations. A wait
cannot satisfy the fresh page read required after handback.

### Check a result after an action

For a delayed result, add one `expect` object to `click`, `click_at`,
`press_key`, `fill`, `type_text`, `set_field`, `check`, `select_option` or
`navigate`. The action needs its usual permission plus `read:page`.
For example, to check for a receipt after clicking once:

```json
{
  "tab_id": "si_agent",
  "handle": "<handle from get_element_handles>",
  "expect": { "selector_present": "output.receipt", "timeout_ms": 2500 }
}
```

| Example `expect` | What WebKit checks |
|---|---|
| `{"url_contains":"/orders/"}` | A substring of the address. Local files use the displayed `file://` address. |
| `{"title_contains":"Order received"}` | A substring of the document title. |
| `{"text_contains":"Thank you"}` | A substring of the body's rendered text (`innerText`). |
| `{"selector_present":"#receipt"}` | At least one CSS match, even if hidden. Use `wait_for_selector` for a positive-size box. |
| `{"field_value":{"selector":"#city","value":"Ottawa"}}` | One readable field matches exactly. As in `get_field`, a toggle uses `"true"` or `"false"` and a multiple select uses a JSON array encoded as a string. Protected controls refuse comparison. |
| `{"row_count":{"selector":"#orders","count":0}}` | One table has exactly that many body rows (0–1,000,000). A missing table cannot match zero. |

Strings are case-sensitive, up to 4,096 UTF-8 bytes. Only a field's expected
value can be empty. The nested `timeout_ms` is 1–5,000 ms (default 1,000).
It starts after delivery and any requested `navigate` quiet wait. Check
`settled` separately when using both. A check stays in the action's frame;
a top-level navigation can check its destination. Replacing a child frame
cannot redirect its check to the parent.

Read `outcome.expectation` for `condition`, `met` and `observed` (`matched`,
`different`, `absent`, `late` or `unobserved`). A table match also reports
the observed `rows`. The check adds no selector, expected string or field
value to the response. Ordinary action data can still include the URL or a
form preview; use `diff: "none"` to suppress previews. The journal omits
`expect` and `explain_last_action` omits row counts.

**An unmet check does not undo the action.** `expectation_unmet` is a
nonretryable tool error with the delivery evidence. A `run` stops at that
step. After cancellation, timeout or a changed share, inspect the current
page before deciding whether to act again. A click or key that showed no
immediate effect can succeed on an observed transition from an unmet
condition to a match. A pre-existing match alone cannot confirm the input.
Page observations cannot establish that a server saved the change.

### Check the last browser action

Call `explain_last_action` with `{}` on the same MCP connection. The reply
names the most recent tab or page action, its browser-assigned call ID,
status, elapsed time in milliseconds, and any delivery evidence or error
code. Reads leave that receipt in place. A `run` reports the individual
action step. A delayed approval keeps the original ID and includes the time
spent waiting. Cancelling a quiet wait after a successful navigation still
reports that WebKit finished navigating.

Only one receipt lives in memory per connection. It excludes page text,
URLs, input values, previews, arguments and error messages. Private work and
disconnect clear it. A fresh connection, including each one-shot CLI call,
returns `available: false`. The journal omits the explanation itself.

Agent opens, splits and restores leave the selected pane alone. Repeating
a pin, group, width, mute or zoom request reports `changed: false` when the
state already matches. `close_tabs` refuses blank or malformed filters.
If another process changes the workspace before a save, inspect the live
tabs after `state_unavailable` before deciding whether to act again.
A failed close keeps the original WebKit document and its writer. A `run`
publishes each step before continuing, so earlier successful steps remain
in effect if a later one fails.

### Point to something on a shared page

`agent_cursor` marks a location without moving the Mac pointer, selecting
the tab, scrolling or sending page input. Pass `tab_id` and either a live
`handle` whose centre is visible or viewport `x` and `y` in CSS pixels.
It requires `act:page` and follows the same shared-page safeguards as a
click. It cannot claim an unowned tab. The result says `attached: false`
for a background view without a pane and for an offscreen Agent tab.
Offscreen Agent tabs stay separate from personal windows.

The violet target and caption are part of the native view. A click or
visible form action places the mark automatically. The caption names the
action and never shows the field value. Check the action receipt to learn
whether the page changed. The mark stays until another action replaces
it, you interact with the page, the viewport moves, the document changes
or access ends. Switching tabs hides it with its page. It accepts no
clicks, never animates and adds nothing to the website.

### Check a click, key or scroll

Use `click` with a current handle. For a viewport point, call
`element_at_point`, then pass its `target.handle` with the same `x` and `y`
to `click_at`. Coordinates are CSS pixels from the top left. The optional
handle guards the exact hit, including inside an open shadow root. A
replacement, a covering element or a different document stops the click.
Without a handle, `click_at` acts on whatever is there now. Both click tools
accept `click_count: 1` or `2`.

Check `outcome.evidence` for a change in focus, selection, control state,
scroll position, DOM or address. A completed navigation reports
`verified: "navigation"`. A download starting or a dialog opening requires
a separate check of `list_downloads` or `get_surfaces`. An observed change
can be unrelated to the action, and a site can react after observation ends.
`no_observable_effect` means the browser observed delivery and saw no
change. `outcome_unknown` means it lacked reliable evidence. **Inspect the
site before repeating either action.** `diff: "none"` suppresses the
change summary. `summary` and `full` both return a change flag and evidence,
without copying page text.

`press_key` accepts a named key or one printable character. Separate
modifiers with commas, for example `shift,option`. Invalid chords fail
before delivery. Shared tabs refuse native keys and use DOM clicks without
requesting keyboard focus. `scroll` takes whole-pixel deltas from −5000 to
5000, with at least one nonzero axis. `scroll_into_view` reports
`already_in_view` when the target is visible and no movement was needed.

### Check what a form action did

`fill`, `type_text`, `check`, `set_field`, `upload_file` and `select_option` return an
`outcome`. `delivered` tells you whether input reached WebKit. `changed`
records an observed change to the control. `verified: "dom"` means the
original field matched the request after its event handlers ran. A repeated
value can match with `changed: false`. To confirm that a site saved an edit,
check the site's response separately. `upload_file` checks that the original
input retained the exact file. It does not verify an upload to a server.

If the page restores the old value (`no_observable_effect`), changes it
to something else (`value_mismatch`) or replaces the field (`outcome_unknown`),
the call fails with delivery evidence. Read the page before deciding what
to do next. `diff: "none"` omits the preview and keeps verification.
`run` includes the outcome even when step data is omitted.

Protected input, including `fill_secret`, reports delivery only:
`verified: "none"` and no observed value change. `fill` returns a Unicode
`character_count` and omits the old `characters` echo. Selectors cannot read
or write protected values. A multiple select accepts a JSON array of strings
in `set_field.value`; the whole selection is validated before any change.

### Work inside an embedded page

Call `list_frames` for an open tab, then pass a returned `frame_id` to
`get_page_text`, `get_distilled_dom`, `get_dom_outline`, `grep_page`,
`read_table`, `get_element_handles`, `get_field` or `wait_for_selector`.
`set_field`, `check`, `upload_file` and `select_option` accept the same
target. Omit the ID to address the top document. The tree is parent-first,
defaults to 32 documents and accepts `max_frames` up to 128. Check
`truncated` and `accessible` before relying on the result.

A button, field or table row handle already carries its document. Pass it
directly to `click`, `scroll_into_view`, `fill`, `type_text`, `press_key` or
`select_option` as appropriate. If a frame navigates, read the tree again.
If a node disappears, read the elements again. An old handle cannot select a
different node at the same position. A child’s box is in its own viewport;
do not use it as a tab-level `click_at` coordinate.

An agent-owned tab can address HTTP(S) frames across origins. A personal
share allows only the approved origin. Other origins and sandboxed opaque
frames have no readable address, name or content on that channel. Saved
credentials stay in the top document. Browser-owned dialogs and native
file selection retain their separate approval rules.

## Saving and recovery

Blood saves visits, bookmarks and finished download records as you browse.
If one list is busy, CrabScape retries it after five seconds while other
lists keep saving. Removing a visit or renaming a bookmark applies only
to the entry you saw. A later visit or a replacement bookmark survives.

About a second after a window, tab or Library change, CrabScape saves a
recovery copy in `ui-patch.json` (mode `0600`). It includes regular tabs,
splits, the active space, window positions, recently closed tabs and
pending Library edits, including edits to a new profile. Private pages,
address drafts and unsent chat text stay out of this file. Sign-in links
reopen as blank tabs. After an interruption, CrabScape recovers the last
completed copy, subject to **Restore session on launch**. Changes since
that copy may be lost. Background tabs stay unloaded until selected, even
when they are the only tabs in a space.

Quitting writes a final copy. Blood checks the workspace revision and
profile storage identities before applying it. Each Library file records
which edits it has saved for each profile. Recovery skips those edits,
so a retry can’t double a visit or bring back cleared history. An older
build’s unnumbered handoff is copied aside for manual recovery because it
may already have been applied.

CrabScape removes `ui-patch.json` only after a successful save. If a save
fails, leave the file in place, check permissions and free space, and open
CrabScape again. It retries before opening a window. If it can’t read a
Library file with pending edits, it leaves both files in place until the
Library file is repaired.

Other damaged Library files or settings are copied byte for byte to a numbered
`*.recovery-<n>.json` file with mode `0600` before starting fresh. The
notice names the copies and can open the support folder in Finder. If
history cannot be read or backed up, browsing can continue with recording
disabled for that session. An unreadable workspace, bookmark, download or
settings file blocks opening or saving until the problem is fixed. Newer
workspace schemas and damaged conversation archives stay untouched.
History writes lock the full read, edit and atomic replacement across UI
and CLI processes. The CLI reports failed writes with a nonzero status.

**Library → History → Clear History…** names the profile and includes visits
hidden by search. Confirming clears its history immediately. A new visit in
that profile during review cancels the deletion. Later visits, other profiles,
bookmarks, open tabs and website data are unaffected.

## Downloads and private spaces

**Library → Downloads** shows transfers for the current profile, including
tabs in other windows and spaces. **Cancel** stops one transfer. Closing a
tab or window or quitting asks before discarding unfinished files. A shell
command cannot accept that choice. **Remove** clears a finished entry and
leaves its file alone. **Reveal** selects a completed file in Finder. New
entries check that the original file still occupies that path.

The browser writes into a private subfolder of the chosen directory (default
`~/Downloads`) and gives the finished file a unique name. If `receipt.txt`
already exists, the next copy becomes `receipt (1).txt`. A missing or
unwritable destination leaves browsing available. Choose another folder in
**Settings** and start the download again.

Blood saves completed, failed and canceled entries to `downloads.json` while
you browse. Busy stores are retried. Uncommitted entries and downloads in
new profiles are saved with the workspace on quit. `list_downloads` reports
only the calling session’s profile.

**New Private Space…** in the sidebar switcher opens a session-only profile
with ephemeral WebKit storage. Its history, bookmarks and download list stay
out of the shared stores. Files you download remain on disk after closing
the private space.

## Deliberate gaps in this pass

- **Documented parity gaps**: [RECONCILIATION.md](RECONCILIATION.md) is the
  authoritative matrix. Major open areas:
  native control parity and longer browsing sessions.
  Agent event delivery stays local to this Mac.
- **Download resume**: transfers can be canceled and revealed, but pause/resume
  and a persistent live-transfer ledger across relaunch are not implemented yet.
- **Private sessions**: the private space is session-only and openly labelled in
  the switcher; there is no separate incognito window mode or command-line
  launch flag.
- **Handoff and cookies**: **View → Open in Sheet…** moves the current regular-profile
  page into a sheet on its own window. **Return to Tab** (⌘W) brings back the
  same page, including unsent form edits and history. The sheet shows the
  current website origin. Return to the tab to review any page requests.
  Take over a shared tab first; agents cannot use the page during Handoff.
  Locking the browser ends the sheet. Cookies opens the profile's read-only list in Website
  Data. Cookie writes through native-kit remain restricted to `bnk_test_`
  preferences in temporary loopback fixtures.
- **Unknown-field preservation**: `save_workspace` merges against the existing
  JSON file at the same path, preserving unknown envelope/document/window/space/
  item/pane/theme/profile fields; saving a loaded document to a brand-new path
  does not carry them.
- **Catalogue limits**: `screenshot(full_page=true)` captures up to the native
  4096 CSS-pixel viewport height and reports `page_height`, `captured_height`
  and `is_truncated` for taller documents; `upload_file` stages inbox or own
  session-out files up to 1 MiB into file inputs; `read_table` handles belong to the
  original document and node. Frame-specific screenshots and coordinate
  clicks are unavailable.
- **Shared-tab proxy** requires the `crab ui` process to be running; shared
  tabs support page reads/actions, not tab-model verbs. Cooperation is runtime
  state and clears on UI exit. Hosted MCP Events relay is intentionally omitted
  (local-only decision).
- The audit digest uses `std.crypto.sha256` (Blood pre-1.0 crypto is unaudited;
  digest is for tamper-evident logging, not a security boundary).
- Local builds need no signing; Developer ID signing/notarization is only for
  distribution and real-profile acceptance remains open.

## Tests

`blood test` covers protocol (catalogue/wire/grant/negotiation), state
(document/layout/profiles/libraries/omnibox/stores/unknown-field round-trip,
shared-context, saved-conversation archive and cooperation round-trip),
agent (policy/audit/wire/reads, sensitive-site gate, injection detector,
journal redaction/retention, page-context person audit tools, per-tab authority), browser (real native WebKit
tabs, cross-origin frames, label and multi-select accumulate), and app (provider, catalogue tools,
`run` policy/stop semantics, profile-scoped history/bookmarks/downloads, file
approvals, media policy, sensitive-site parking and approval expiry,
`request_permission`/effective grant extension, native dialogs/surfaces,
corrupt-store recovery, settings/setup config, MCP tool calls/approvals/person/
read-only opt-in, session registry wiring, page-session select/pull/answer,
disconnected and cancelled restored-turn refusal, work submit/update/cursor
listing, live revision-bound verdicts, scoped work cursors, attention coalescing and review transitions,
person-channel
chat/ask_user timeout, and UI patch operations for tab rename/pin,
profile/space creation, terminal download records and stripping session-only
private profiles). Sign-in coverage includes S256 PKCE, callback validation,
profile isolation, transient URL handling and credential consent. A loopback
server delays its 303 response beyond the click wait, then verifies that
WebKit follows the redirect, keeps the HttpOnly cookie in one store and
clears it on logout. The native runner also connects a real stdio writer
to check CLI sharing, handback and disconnect. It simulates Mac owner
decisions. The Google test connects the account panel to Blood, supplies
the system callback and intercepts the two HTTPS requests in memory. It
checks cancellation, unverified email, expiry, confirmation and removal
with a test Keychain. The runner also checks Website Data with disposable
WebKit profiles and verifies the surviving cookie and local preference in
a new process.
See [Sign-in](SIGN-IN.md) for local build requirements.
