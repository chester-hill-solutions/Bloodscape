# CrabScape

CrabScape is a browser for people and agents. Work side by side in split
panes, send an agent a passage or an annotated screenshot, or share control
of a single tab and take it back when you want.

## Platforms and builds

Run `make` at the repository root to build with WebKit. The build stops if
the selected platform's WebKit dependencies are missing. It never switches
to another engine.

| Use case | What to run | Platform and engine |
|---|---|---|
| Desktop browsing and local agents | [Install the Blood toolchain](blood/README.md#build-and-run). After `make`, run `./crab ui` or `./crab mcp`. | Apple Silicon, macOS 15+, AppKit and `WKWebView` |
| Browser automation in an isolated Linux guest | [Prepare the WPE dependencies](docs/wpe-headless.md#build-and-exercise-it). `make` builds `crab-headless` and `crab-mcp` under `dist/wpe/release/`. | Linux, WPE WebKit 2.54+, display-free or Wayland |

The screenshots and features below cover the [Blood workspace](workspace.blood).
Its command line and MCP server use the same macOS executable as the desktop
app. The Linux service has its own tool set and runs without the desktop
workspace. The [earlier Rust desktop app](rust/README.md) uses Rune and CEF.

For a Linux smoke check, use a non-root account in a disposable VM with
only loopback enabled and with the WebKit sandbox available:

```sh
make
CRAB_WPE_NETWORK=loopback dbus-run-session -- dist/wpe/release/crab-headless \
    --once --sandbox --support-dir "$HOME/wpe-test" --url about:blank
```

The [Linux WebKit build](docs/wpe-headless.md#scope-and-limits) is for
engineering use. It exposes 25 of 28 tools. The published container,
installer and plain Cargo build without `wpe` still use Chromium.

## Screenshots

| Workspace | Split panes |
|---|---|
| ![Bloodscape workspace](docs/screenshots/workspace.png) | ![Split panes](docs/screenshots/split.png) |

| Profiles & spaces | Long page / agent workspace |
|---|---|
| ![Profiles and spaces](docs/screenshots/profiles.png) | ![Long page](docs/screenshots/long-page.png) |

## Share a passage or a picture

Highlight text and right-click **Share with Agent** (⇧⌘E). **Send as Text**
shows the exact highlight. Switch to **Send as Element** to review the item
you clicked, including its role, label, visible words and position. Right-click
an item without highlighting to start in Element mode. Click outside to keep
the draft and add another passage from the same page.

For a picture, choose **Snip** (⇧⌘S). Drag over the page, then use the pen,
arrow, box or solid redaction tool. Choose **Preview → Attach to Chat**.
You can also press **D** for precise coordinates or **Space** for the whole
visible page. The browser captures the web view only.

Review the attachments, add a note if you like, choose a connected agent
and press **Send** (⌘Return). Replies appear in the page's conversation.
Sending a snapshot grants no live tab access. An agent can retain what you send.

| Review a highlight or element | Draw and redact before sharing |
|---|---|
| ![A compact Share with Agent popover with an optional note](docs/screenshots/share.png) | ![Snip showing an arrow, box and solid redaction over a selected area](docs/screenshots/snip.png) |

## Desktop browser and local agents

`crab` is an own-tab browser and agent surface built in Blood on embedded WebKit
through our [Blood Native Kit fork](https://github.com/wra-sol/native-kit) — **no Chromium, CEF or Electron**.

- **Workspace model** — profiles, spaces, panes, split layout, tabs, folders,
  pin/reorder, archive/restore, v7 JSON envelope, history/bookmarks/downloads,
  settings and omnibox.
- **[Browser lock](blood/README.md#browser-lock)** — opt in to Touch ID or
  your Mac password at launch and after sleep. **⌥⌘L** hides the workspace
  and ends agent sessions. Website prompts wait for **Review Page Requests**
  (⌥⌘R). An arriving request leaves your window, selection and draft alone.
- **[Sign-in](blood/SIGN-IN.md)** — keep website sessions by profile, link a
  verified Google identity with a configured OAuth client, or approve one
  saved password fill for an agent. Account & Security shows passkey availability.
- **Native browser engine** — background `WKWebView` tabs, enriched DOM/ARIA
  snapshots (id/name/href/class/value/editable/in-viewport), real clicks/typing/
  keys/select/scroll, back/forward/reload/stop, zoom, evaluate, capture and
  bounded `preview_text` page text.
- **Native window UI** — `crab ui [url]` opens a workspace window with an appearance-aware
  drag-reorder tab sidebar (inset selected pill, clean ellipsis, profile/space
  management menu), tab rename/pin/close context actions, address bar, SF-Symbol
  toolbar, loading/error status pills, zoom, bookmark star, interactive Library
  (History/Bookmarks/Downloads/Work/Saved with search, open/restore, remove,
  clear, live download progress/Cancel/Reveal, work review decisions, and
  session-only Check Result observations), chat Save/Stop Saving with autosave,
  restored drafts/answers/revision metadata, page-thread panel with unread tab
  badge and waiting-request cancellation, Find in page, Split Right/Down pane creation
  moved to the File menu and tab right-click menu, camera, microphone and location
  prompts (location on macOS 27+) with per-profile Site Permissions, rounded split panes with
  active-pane outline, Handoff/Cookies, a session-only private space (New
  Private Space…), and a responsive Agent chat pane. Tab order, URLs, documents,
  pins, renames, profile/space changes and split layout are patched back across
  opened spaces on close.
- **Media tools** — `media_probe`, `film_frames`, `media_transcode` and
  `image_thumbnails` are mapped into the tool catalogue under `use:media`.
- **Keyboard and media** — [⌘K, address suggestions, Find and printing](blood/README.md#finding-a-page-or-a-command), a local start page and per-tab playback controls.
- **Agent surface** — the [catalogue](blood/protocol/catalog.blood) defines
  75 tools. Call `capabilities` in a session to see which tools its grant
  permits. Tools cover page capture/text/table/grep/form/upload/waits, tab and
  split-pane operations, pinned/moved tabs, pane widths and restore-last-closed,
  plus immutable grants, policy evaluation, session registry, SHA-256 digest
  audit and profile-scoped reads. **Agent → Agent Sessions…** shows connected
  clients, their grants and the last 20 calls without page contents. Review
  requests in the browser, pause agents or end sessions. Only the person can
  approve; sensitive sites require a decision for every action. Person channel:
  the Agent chat pane and file-backed prompt channel back `ask_user`,
  `report_activity`, `send_feedback`, `submit_work`, `request_permission` and
  `fill_secret` (use `crab tool ... --person`, `crab mcp --person` or
  `crab serve --person` for an explicit person-capable grant). Approvals honor
  the sensitive-site gate and 120s expiry; `request_permission` blocks for a
  person decision and extends that session's grant; `get_journal` reads a 0600
  per-session redacted journal; page-content envelopes carry `injection_signal`
  and `provenanceClasses`; read-only observer sockets, corrupt-store recovery
  copies, native page dialog/file/auth surfaces, settings/setup utilities and
  addressed page requests with a preview, a recipient picker, local id-only
  notifications, private in-memory delivery, unread counts and cancellation,
  follow-ups and exact-passage revisions, explicit
  shared page-context snapshots with stale/remove UI and
  person audit rows, a count-only work alert, a live **Work** pane and Library inbox
  with revision checks, private tab-only work and `crab work review`, the
  opt-in bounded `conversations.json` archive (`crab conversations`),
  person-owned site permissions, Keychain-backed write-only
  credentials (`crab credentials`), explicit shared-tab cooperation over the
  authenticated UI IPC proxy, and the `--agent-ui` `shell-control.sock` are present.
  The sidebar shows who has control of a shared tab and when it was handed
  back. Each tab has a single writer. Read-only clients cannot claim tabs.
- **[Connect an Agent](blood/README.md#connect-an-agent)** — preview a client
  configuration, choose a connection and review a page excerpt before sending.
  The panel shows when the browser accepts that session’s first reply.
- **Local MCP** — stdio, private Unix sockets, loopback TCP and opt-in
  [streamable HTTP](blood/README.md#local-mcp-transports). Browser events
  arrive on the connection or an authenticated SSE stream. `crab doctor`
  reports live clients, capacity and stale connections without using a slot.

## Build, test, run

Requires Blood 0.0.22 on Apple Silicon with macOS 15+, Xcode Command Line Tools and
a logged-in GUI session for WebKit (see [blood/README.md](blood/README.md)):

```sh
blood pkg lock && blood check && blood test && blood lint
blood build crab.app.main -o ./crab

./crab --support /tmp/crab-support init
./crab --support /tmp/crab-support fetch https://example.com
./crab --support /tmp/crab-support open https://example.com
./crab --support /tmp/crab-support ui https://example.com
./crab --support /tmp/crab-support settings set default-zoom 1.2
./crab --support /tmp/crab-support setup --client codex --questions
./crab --support /tmp/crab-support work list
./crab --support /tmp/crab-support tool media_probe '{"path":"/abs/file.png"}'
./crab --support /tmp/crab-support tool navigate '{"tab_id":"si_agent","url":"file:///tmp/a"}' --ask
./crab --support /tmp/crab-support serve --socket /tmp/crab.sock
./crab --support /tmp/crab-support doctor
./crab --support /tmp/crab-support mcp
```

## Scope and remaining work

The Blood rewrite covers the product layers, native WebKit pages, multiple
AppKit windows, tabs and split panes, handoff and cookie controls, a chat pane and person
prompt channel, profile/space management with session-only private space, live
download progress/cancel/reveal, interactive Library/bookmarks/Find, all 75
catalogue tool descriptors, approval parking/UI, and local MCP endpoints
including the `--person` opt-in, sensitive-site approvals, session grants,
redacted journal and prompt-injection signals. Remaining gaps reconciled against
the original ADRs/docs/plans are tracked in
[blood/RECONCILIATION.md](blood/RECONCILIATION.md):
download pause/resume, full-page screenshot stitching, distribution signing and
notarization, and real-profile acceptance.
