# crab-browser

**The application is called CrabScape.** The repository remains `crab-browser`. The active product direction is fully Rust with Rune and the Harbour redesign; [MASTER-PLAN.md](MASTER-PLAN.md) owns the implementation order. Preserve data/schema/ID and `CRAB_*` compatibility while replacing legacy entrypoints. SwiftPM target and process names below describe the historical Swift implementation. The `spike/` tree and its probe scripts are retired: their receipts live in [`evidence/`](evidence/README.md), and the scripts remain in git history at `d4b29067`.

A macOS browser built so that **agents can drive it safely** — not a browser with an automation
bolt-on, but one where the agent surface and the safety boundary were designed into the structure
before the first feature.

Status: the Rust/Rune product target is active with bounded V29 Harbour tab/picker and personal/private/agent acceptance. Full product replacement, Swift retirement and release remain open; see [MASTER-PLAN.md](MASTER-PLAN.md). Older live-app reports below describe historical Swift evidence.

---

## What this is

A web browser for macOS. You use it like a browser. Separately, a program you already run on the
same machine — Claude, Cursor, Codex, a script — can ask it to do things: list the open tabs, read a
page, later navigate and click. That second half is what this project is actually about.

The reason it is a new browser rather than a plugin for an existing one is that the interesting part
isn't the features, it's the **boundary**: letting a program you trust drive a browser that holds
every login you have.

## Why

Three bets, each of which is checkable rather than aspirational:

1. **Browsers are about to be driven, and the winners will be legible.** Today an agent driving a
   browser is a mass of brittle CSS selectors and screenshots. The browser that exposes its own
   structure — windows, spaces, tabs, pages — as a stable, addressable interface is the one agents
   work reliably against. Our whole domain model exists to make that addressable.

2. **The engine decision must stay reversible.** The browser is built on CEF (embedded Chromium) for
   **CDP and web-compat parity** — and deliberately *not* for extensions: the Wave 2 spike found CEF's
   extension API **absent from the pinned distribution entirely**, which is a correction `ARCHITECTURE.md`
   §1 carries rather than hides. That choice is quarantined behind a seam, and **a script fails the build if
   any code above the seam so much as imports CEF** (`scripts/check-engine-seam.sh`). Swapping engines later
   is a backend change, not a rewrite. That constraint has already paid for itself: the entire agent surface
   landed without touching the engine.

3. **Safety is not a hardening pass.** An agent attached to a browser is a key to every session the
   user is logged into. So the authorization boundary is being built *before* the first action an
   agent can take, not after. The reasoning, and the layering, are written down in
   [`AGENT-SURFACE.md`](AGENT-SURFACE.md).

## Where the design came from

From the requirements of an agent-drivable browser: an accessibility-tree
addressing scheme, a distilled-DOM provider, and a typed DevTools command/event protocol.
That is the source of the addressing model, the tool catalogue and the "browser-level vs
page-level, two surfaces" split.

## Status today

For the baseline, ownership, remaining work and next action, use **[MASTER-PLAN.md](MASTER-PLAN.md)**, the sole active execution plan. The primary application is now `rust/crab-app` / `crabscape`. V26 combines personal A/B, Private and a dedicated Agent profile under one workspace writer. Its recorded clean source export built and packaged identical browser/helper bytes through the pinned Rust/CEF path, with no Swift commands or host.

The [V29 receipt](evidence/rust-harbour-validation.json) records 201 distinct Rust tests, 13 SDK/packaging checks, native organization/picker journeys, preserved page input and personal typing, profile boundaries, restored tab names/pins/order and two clean exits. The [V26 receipt](evidence/rust-product-validation.json) retains the earlier product promotion and clean-export evidence. All 69 descriptors remain discoverable and eleven tools execute. V29 adds tab rename/pin/reorder, live titles and a current-space address picker; space/folder organization is next. Full service/tool/store/native parity, real profiles, distribution and complete Swift retirement remain open. Historical Swift capabilities below supply behavior references; maintaining or rebuilding Swift does not gate Rust work.

### Historical Swift capability inventory

The following inventory and interaction descriptions record the legacy Swift implementation. They are behavior references for Rust migration, not claims that every feature or tool already executes in Rust.

| Area | State |
|---|---|
| **Runs as a browser** | Sidebar with three tiers, omnibox, **n** panes, nested side-by-side and stacked groups, pane/tab drag-to-split and center swaps, undoable pane movement/rotation/resizing, saved layouts, **spaces as separate instances** with their own tabs/panes/profile, per-pane viewport width, archive ("close ≠ quit"), session restore, history, **bookmarks**, downloads, settings |
| **Verified by using it**, not by reading code | Session restore across a relaunch · a real 1 MB download recorded complete with our own destination · undo/redo with the archive unchanged · ad/tracker filtering that reports every block · `⌘L`, the search-engine setting, and the settings surviving a relaunch |
| **Agent surface (MCP)** | Read and acting tools over stdio and a loopback port that requires a token: page text, structure, handles, screenshots, **`get_field`/`set_field`** for one form field (including a hidden model), real input (`click`, `type_text`, `fill`, `press_key`, `scroll`), the tab verbs, and `send_feedback` — an agent can report friction in the MCP surface or the browser itself, stored locally for you to read or copy. Every result is tagged by provenance |
| **Events** | `GET /mcp` opens a server-to-client **stream** (`text/event-stream`), so an agent acts and then *waits* instead of polling: `tab_created`, `tab_closed`, `navigation_started`, `navigation_finished`, `load_failed` (which says whether it was a *refusal* or a *failure*), `title_changed`, `download_started`, `space_changed`, `agent_action_completed`. Scoped to the agent's profile and carried on the same authorization boundary as the tools |
| **Blocking waits** | `wait_for_navigation` — waits for a tab to settle and returns **evidence** (url, title, `is_loading`, `timed_out`, a timestamp), not a bare boolean. This is what gives a **stdio** client the act loop: the loopback port can be *told* an event, stdio cannot, so for that client a blocking call is the only way to "navigate and wait" |
| **Authorization boundary** | **Enforced on both transports**: a deterministic policy engine, per-session capability grants, and an append-only audit log. The four non-negotiables (loopback-only, token required, no CORS header, no chunked bodies) were verified with raw requests against a running build |
| **DevTools (CDP)** | **Off by default** and opt-in. Playwright and Puppeteer connect when it is on; an external agent did exactly that for an hour. When it is on, the Agent panel's connection controls name the unmediated path and whether a client is attached, and `capabilities.unmediated_devtools` tells an agent that those actions are not audited |
| **Terminal panel** | A local shell (`zsh -l`, started in `$HOME`) in a bottom dock, toggled by **⌃`**. **Person-only and session-scoped**: no agent tool opens it, and its buffer is not on the agent surface. While the shell is focused it owns the ⌃-chords and every ⌘-chord stays the app's ([`TERMINAL-PANEL.md`](TERMINAL-PANEL.md)). Code and gates are green; the live on-screen check is still owed |
| **Historical Swift verification** | `./scripts/check.sh` recorded **2373 tests (1028 XCTest + 1345 swift-testing)** with legacy gates. These are not Rust acceptance or a Rust shipping prerequisite; Rust checks and packaged acceptance are defined in MASTER-PLAN.md. |

**Historical Swift command catalogue:** its unimplemented ledger was empty. This does not describe the current Rust feature/tool coverage. The legacy catalogue test asserted that status: multi-window, Little Window and Close Window all landed, and `View Library` was
**removed** rather than left disabled because there is no Library content to show (the Easels and
Notes that would fill it were removed with E10). **Close Window** is separate from ⌘W: with another
window it closes only that window and archives its tabs; as the last window it quits rather than
leaving a windowless app. Boosts,
notes, easels, and space-theme editing were **removed from the command catalogue**
rather than left as disabled menu items: none has a model/editor surface yet, so there is nothing for a
menu row to do. Website permissions can be saved in cooperation controls and applied when the site asks again. Find in page **has** landed (`⌘F` / `⌘G` / `⇧⌘G`) — with **no match
count** in that historical Swift snapshot. The Rust CEF host now has actual Find-result callbacks and bounded live count/highlight acceptance. An agent can read a page
(`get_page_text` returns what the page renders, labelled `pageContent`), and can **wait** rather than
poll — by subscribing to the event stream, or with `wait_for_navigation` for a client that has no
stream. `wait_for_selector` / `wait_for_load_state` have since landed — with a vocabulary of only the two
states the engine actually reports (`settled`, `loading`), and the richer ones **refused rather than faked**.
The last two events landed with the surfaces that give them meaning (`title_changed`, `download_started`), so the
event vocabulary of `AGENT-SURFACE.md` §5 is now **complete**; `agent_action_completed` had already landed with
the acting verbs and the visible cursor. The agent's **read family** has begun: `get_distilled_dom`
returns a page's
title, language, headings and links, on the console channel `get_page_text` proved — and
`get_element_handles` returns the page's addressable elements (role, text and a box) as handles that are
stable only while the DOM is, so an agent can **find** what to act on — and `click` acts on them with **real
input events** through Chromium's own input pipeline, which is what makes this competitive with Playwright
rather than a script pretending to be a person. The read also takes an optional `selector`: every visible
match becomes addressable, including a plain-text row that carries no interactive role, with `tag`/`id`/`name`
identity — the batch form of an outline, for a file list or a report table. The cooperation build now delivers text, clicks, control keys and scrolling directly to the target
browser's native input view. It does not change the person's window first responder. The live
renderer was checked by a regression probe (retired with the spike, `d4b29067` has it); earlier
delivery investigations remain in `HANDOVER.md` §4.N.

## Pane workspace

Drag a pane's header/title area, or the grab handle beside a sidebar tab, onto another pane.
Drop near its left, right, top or bottom edge to place it beside that page; the preview shows
the destination. Drop in the center to swap positions. For example, keep one large page on
the left and stack two related pages on the right.

Each pane's actions menu also offers **Move pane** with the same destinations and **Rotate this
split** for its nearest group. Other groups keep their direction. Drag a divider to resize a
group; each completed move, rotation or resize is one Undo step. Pane identities, live forms,
viewport settings and unsent drafts stay with their pages. Layouts restore with the workspace.
When the minimum pane sizes exceed the window, scroll the workspace to reach the remaining panes.

Double-click a pane's header, or choose **Focus Pane** from its three-dot menu, to temporarily fill
the workspace with that pane. **Escape**, another header double-click, or **Restore Layout** returns
the same arrangement and proportions. Other pages stay alive. Selecting another page keeps that
page visible; switching spaces or closing down to one pane ends focus mode. Focus does not restore
after quitting. Open panels and active gestures take Escape first.

Choose **Equalize Panes** from a pane menu or the command palette to balance the existing groups
by their page counts. It preserves grouping and direction and uses one Undo step. Layout commands
show the arranged view so their result is visible. Both commands are person actions.

Pane headers and grab handles show an open hand, a closed hand while dragging, and a no-drop
cursor outside valid destinations. A small movement threshold keeps header clicks from moving a
pane. The three-dot menu and other header buttons stay clickable. Dividers highlight on hover and
while resizing. Escape cancels either gesture;
closing the window or switching apps releases its cursor feedback. The agent's last page action
has a separate violet target with a short **Agent clicked** or **Agent typed** label. Its label fits
inside the visible page, including fixed-width panes; the target stays at the actual action point.
The marker never blocks page input and clears on the same person interactions as before.

Workspace schema 6 stores nested layout; schema 5 and earlier migrate forward. Older app builds
refuse newer workspace files rather than silently flattening the layout. Agent clients can read
the configured `pane_layout` and optional transient `expanded_pane_id` metadata; rearranging panes
remains a person action.

**Windows.** **⌘N** opens a new window with its own empty space in the same profile. Windows share
one workspace, so a tab added in one exists in the other, but each window keeps its own active space
and pane selection. Both persist and restore; closing one leaves the other running, and closing the
last quits. The agent's `list_windows` reports every window.

**⌥⌘N** opens a **Little Window**: one compact, throwaway window on a single space in the profile you
are already in, with the sidebar tucked away so the page gets the room. It is deliberately not a
smaller ⌘N window — it is never written to the workspace, so quitting with a peek open does not bring
it back at launch, and closing it archives its tab rather than destroying it.

## Cooperation

Select page text and choose **Ask agent**, right-click an element, or press **⇧⌘A** to preview
context from the current page. The person-opened **Agent** panel keeps the page visible beside the
conversation, pending questions, activity, and saved work review; open it from the sidebar's
**Agent** row or **⇧⌘Y**. Preview the excerpt and page address, choose the connected agent, confirm
sending personal-page context, and send. Sending an excerpt does not share the tab or grant browser
control.

**One chat per page.** Every tab owns a durable page session (`ps_…`), separate from the agent's
transport session (`as_…`). Selecting a tab makes its thread the active one, so the Agent work panel
is always about the page beside it — asking on one tab never appends to another tab's thread, and
switching back restores what you typed. A bubble on a sidebar row counts unread answers for that
page and opens its chat. Page sessions are saved in `page-sessions.json`; private pages and private
shared excerpts are never written. An agent binds to one page's chat with
`select_page_session`. For a request notification, `select_page_session(turn_id: pt_…)` selects only
the explicitly sent conversation and captured excerpt, without granting live page access or control.
`get_person_turns` / `answer_turn` then see only that thread — switching
pages keeps both, and a call with no page selected is refused with `noPageSession`.

**Shared context is explicit.** A chat sees only its own page. Right-click another tab and choose
**Share with This Page's Chat**, or use **Add page text** in the composer's **Page context**
disclosure; the snapshot appears under **Also attached**. A navigation marks it **From the previous
page** rather than silently replacing it, and it can be removed. The audit records the share,
removal and invalidation by id — never the page text.

**Agent tabs outlive the command that opened them.** A tab belongs to its page session, not to the
`crab exec` connection. When that connection ends the tab stays, so a later `crab exec get_field` can
read the same work; closing the tab is still a person action and still archives it.

The connected agent is notified of each request over its own connection — the stdio socket or its
event stream — and replies with `answer_turn`; the notification carries only an id, so
`get_person_turns` remains the authoritative read. The browser does not require the person to send
the agent listening instructions. Requests that go unanswered remain visibly sent and expire after
five minutes. CrabScape runs no model and cannot make an idle client that ignores notifications
answer. A compatible agent can answer and revise the request without copying prompts between
applications.

Use **Follow up** to keep the same source excerpt and conversation, then **Keep answer** to add
an agent-labelled result to durable work review. Conversations start as temporary; **Save on this
Mac** explicitly saves the selected conversation's source snapshots, replies and unfinished drafts,
including future updates. Private conversations remain temporary. Closing the panel keeps requests
waiting. Replies never open it or move your tab; a passive count signals unread replies. Disconnects
cancel delivery and never silently resend a request to a replacement session.

Use **Conversations** to search and switch between page threads. Each thread keeps its own unsent
question, captured excerpt, selected agent and pending revision while the browser remains open.
Asking about another page preserves that draft. Switching back requires fresh sending consent;
it does not navigate to the source page or share it. Replies in other threads add an unread count
and leave the selected thread and composer alone. **Copy answer and sources** copies the stored
reply and its matched excerpts with their captured address as plain text. Drafts and conversations
remain temporary unless explicitly saved; **Keep answer** creates a separate work review record.

Saved conversations return in the chooser after reopening the browser. **Resume saved conversation**
opens the most recently updated saved thread only when clicked. Restored requests are disconnected,
source excerpts are historical snapshots, and sending requires a live agent and fresh consent.
No page control or live element binding is restored. **Stop saving** removes the local archive copy
while keeping the current in-memory conversation. Archive failures are visible and preserve the
existing file; corrupt or newer archives are never silently replaced.

The current-task row shows observed state: **Request sent**, **Waiting for reply**, **Needs
you**, or **Reply received**, with a relevant next action. Delivery is a fact about the connection;
it does not imply that the agent is currently working. Stale revision instructions remain saved and
point to the newer reply for review; they cannot overwrite that reply without a valid new target.

A live connection is what **Listening** means. The browser holds a delivery channel for every
session it opened — the `crab-mcp` socket for a stdio client, its event stream for an HTTP one — so
requests are pushed to the agent without anyone asking it to start listening. The last request pull
is shown as history, not as the thing that grants reachability. Disconnected drafts are retained.
Preparing a retry restores the question and captured context, then requires a person to choose a
live session and confirm sending it again.

Agent setup asks which app you use: **Codex**, **Claude Desktop**, **Cursor**, or another MCP app.
It copies the matching setup format (TOML for Codex; JSON for the others), shows where to add it,
and gives client-specific restart and recovery instructions. Existing settings are never edited.
Cursor also offers **Add to Cursor…**, opening Cursor's own install confirmation with the local
server configuration and no page content; manual setup remains available.
The app choice is kept for this browser session and never selects or authenticates a connection.
Choose the actual **Connected agent** separately when it appears.

For a first task, **Prepare page summary** captures the current page and opens a suggested question
for review. **Ask my own question** opens a blank question instead. Both still require consent
and an explicit Send; neither shares a tab. Existing conversations and passage revisions are
preserved when continuing setup. **Need help with this step?** follows observed connection and reply
evidence and gives the selected app's recovery steps.

The panel offers explicit recovery actions for stalled work rather than instructions to paste into
the agent. **⌘Return** sends the prepared request; Return adds
a line. Revision retries retain their exact passage target and require fresh consent. A disconnected
revision stays with its original session; **New question for another agent** preserves that draft
and opens a blank question rather than silently changing its meaning. A late page preview yields
to newer page input, editor focus, or another conversation.

Agents can attach literal `source_quotes` from the sent excerpt. The browser rejects invented or
altered quotes and labels accepted ones **Matched in sent excerpt**. **Show source** finds the quote
only in the same live document; changed pages keep their captured evidence. Kept answers preserve
quotes, source address and capture time in work review, subject to the existing private-page rules.

Select a passage in a reply and choose **Revise selected passage**, or use **Revise whole answer**.
The agent returns a replacement for that exact Unicode range. The browser preserves everything
outside the range and keeps the earlier reply. Late revisions based on superseded answers are
rejected. These are local reply revisions; website submissions are not rolled back.

Press **⇧⌘O** to search tabs, bookmarks and history in the current profile. The same ranking feeds the
address bar's suggestion dropdown as you type. Arrow keys choose a result and Return switches to its
existing tab or opens the page. Search includes titles, addresses and space names; private profiles
never query persisted history. **⌘D** (or the star in the address bar) saves the current page to the
**Bookmarks** panel, and the saved link stays a suggestion after the tab is gone.

**Importing from another browser.** **Library → Import from Another Browser** reads the local
Chrome, Chromium, Brave, or Edge profile you choose. It first shows a dry run: how many bookmarks and
history rows are new, and how many URLs are already present. Only the new rows are written, into a
new **Imported Bookmarks** space and the current history log; existing bookmarks and history are
never overwritten, and the skipped counts are reported.

**Profiles.** **File → New Profile** creates a separate browsing identity with its own cookies,
history, and sign-ins; **Change Profile** switches to that identity by selecting one of its spaces.
Each profile has a stable storage ID, so renaming it cannot move its storage. Switching never
relabels the space you are already working in.

**Folders and spaces.** **New Folder** groups the active unpinned tab under a folder; folders can be
collapsed individually or all at once, and their collapsed state and membership persist. **Manage
Spaces** renames or reorders the spaces in the window.

Open the panel's connection and tab controls to copy MCP configuration or explicitly share a tab
when the agent needs to act on the live page. The bundled `crab-mcp` supplies the connection; your
existing agent supplies the reasoning.

**Guided setup** shows three observed steps: connection, request delivery, and the first accepted
reply. Copy the configuration into your agent's MCP settings and choose the connection; delivery
follows from it, so there is nothing to paste into the agent. **Prepare first question** previews
the current page for that agent;
review the excerpt, write a question and confirm sending it. An existing conversation resumes
with its draft, recipient and revision target intact. Setup never sends a question or shares a tab
automatically. A checked reply confirms delivery on that connection, not answer accuracy or future
availability. Reconnecting starts with fresh evidence.

Configuration uses the bridge bundled beside the running app executable and includes this browser's
support-directory path. Copy it again after moving the app. If the bridge is missing or cannot run,
setup explains the problem instead of supplying a guessed command. CrabScape does not edit another
client's configuration, start its model, or copy authentication credentials.

A share grants that session access to one tab on one origin. Clicking or typing in the page takes
control back. A **Hand back** control then appears in that pane's header; it can carry an optional
note, which the agent reads from `get_cooperation` (or receives as the answer when it is waiting on a
question). Handing back requires a fresh page read before another edit. **Pause all agents**
revokes current page authority, and **Disconnect all** closes both HTTP and stdio clients. Agent page
input targets the browser directly and does not change the person's window first responder.

Reviewed work separates the **Agent claim** from **Browser observations**. Use **Check result**
to capture existing referenced pages, optionally entering an exact phrase to look for. A match
means the page reported that literal text at check time; it does not establish that a website
submission or server-side save succeeded. Partial captures, unavailable pages and pages changed
since the check are labelled explicitly. Editing the phrase applies to the next check; the earlier
capture keeps its own phrase and timestamp. Updating a claim requires a new check and preserves
any phrase you are typing.

The ready-work count and the **Review** tab open a dedicated review view, with ready results
first. The **Conversation** tab retains the current question separately. Approval and other
review-only decisions retain the claim's observations; a new agent submission requires a new
check even when its text is identical. Capture details expand without crowding the primary decision.

These observations and phrases stay in the current browser session. They are excluded from saved
work, agent responses and audit logs. Private work and private or unresolved pages are not read.
Checks read at most five references with an 8 KiB excerpt and two-second budget per page; the
twenty most recently requested checks are retained. A check never opens a page, shares it with an
agent, changes the selected tab or moves keyboard focus. **Approve result** remains a separate
person decision.

The 35-tool MCP surface includes native Unicode text input, `fill`, `press_key`, `scroll`,
`click_at` / `element_at_point` (point addressing, for surfaces with no addressable controls),
`get_cooperation`, `submit_work`, `list_work`, `get_person_turns` and `answer_turn`. New documents invalidate old element handles;
covered, disabled, moving and non-editable targets are refused. Tool success describes delivered
input, not proof that a website completed a transaction.

Submitted work appears in the person-opened **Agent work** inbox. Results, referenced tabs and review
comments survive disconnects and relaunches; private-profile results stay in memory. Approval records
the review only: it does not submit a website form or automatically return control to the agent.
Schema v5 preserves existing v1–v4 workspaces. Agent-created results can be kept; completed or
discarded results can be removed from the inbox.

`list_work` now returns a bounded page (`items`, `count`, `has_more`, optional `next_cursor`). Pass
the opaque cursor back to continue the same session's snapshot; `limit` is an upper bound of 1–50,
default 20. Full nested replies fit 1 MiB, so large results may produce fewer items. New submissions
appear in a fresh listing. Clients must follow the page fields rather than assume an unbounded array.

Turning off tab restoration preserves saved work, favorites, pins, profiles and archive history.
Ordinary tabs move to the archive and startup opens a fresh tab. If the saved workspace is corrupt
or comes from a newer schema, its original bytes stay untouched. New work autosaves to a separate
recovery file, reused on subsequent launches, with a persistent notice and **Show recovery file**.

**Remember agent sign-ins** opts into a separate persistent agent profile after relaunch. Personal
cookies are not copied into it. Sharing authority always expires at session end. Site permission
decisions are profile/origin scoped; private decisions stay in memory, and agent-controlled pages
cannot inherit media permissions. Because the current engine callback is synchronous, choose an
allowed site permission in cooperation controls and then ask the site again.

Permission decisions use a stable profile identity across relaunches. Older broad personal-profile
grants are discarded and need a new decision. Taking over an agent tab and stopping its share
leaves it with the person; an explicit new share transfers ownership and requires another page read.

`scripts/bundle.sh` embeds `crab` and `crab-mcp` in the app. `scripts/release.sh --help` describes
Developer ID packaging and notarization; the signed distribution runtime enables Chromium sandboxing
and system Keychain storage. Actual signed release validation requires the owner's credentials.
`CRAB_UPDATE_FEED_URL` configures an HTTPS JSON feed (`version`, `downloadURL`, optional `notes`,
`sha256`, optional `minimumSupportedVersion`), and `scripts/update-feed.sh` writes that manifest with
the archive's digest. With a `sha256`, **Download & Install** refuses bytes that do not match the
digest, then requires the archive to contain one app with this bundle identifier, a newer version and
a signature from the same Apple team; it replaces the app atomically and relaunches into it. Without
a digest the panel only offers the download page, because the app cannot verify what it would
install. Development builds without a feed make no update request, and nothing installs without a
person choosing the button.

**Release-artifact boundary checks.** `scripts/release-boundary-smoke.sh` runs against any bundle and
is repeated by `scripts/release.sh` on the signed candidate and after notarization. It proves
tier-2 and CDP are off by default, the HTTP listener is loopback-only, tokenless and bad-token
requests get `401`, a `file:` navigation is refused, an agent session cannot read a personal-profile
tab, the audit holds digests rather than page text or URLs, and the bearer token is absent from
discovery, status and the audit. `RELEASE-THREAT-MODEL.md` plus `scripts/release-threat-review.sh`
make a new tool, entitlement, route, network-capable source file or persisted product file a
deliberate, reviewed act; the gate runs in `check.sh` and in `release.sh` preflight.

**Diagnostics and crash reports.** Settings → About has **Export Diagnostics…**, which writes a zip
to Downloads: app version and build, OS and architecture, redacted settings (counts and booleans
only — no URLs, host lists or tokens), recent content-free `os_log` lines, the connected agent
session summary, and any local crash reports. **Keep local crash reports** is opt-in and off by
default: on an abnormal exit the next launch reads macOS's symbolized `.ips` report and keeps the
version, build, OS, exception and faulting stack — never page content. Nothing is uploaded; remote
delivery remains a separate decision.

Showing a background work tab keeps the same renderer and live document, including unfinished
forms. After a debug bundle (`CRAB_CONFIGURATION=debug ./scripts/bundle.sh`), run
`python3 spike/tools/coop-handoff-probe.py` to verify sharing, takeover, correction, fresh-read
handback, review, and background handoff against a disposable local form. It also runs an external
MCP peer to verify selected-text requests, correction, keeping an answer, and element context. It writes evidence into
a temporary support directory and never uses the personal browsing profile. To explicitly test a
real authenticated Codex client, add `--real-agent --codex /path/to/codex`. This uses an ephemeral,
read-only client run with only the two request tools against the disposable fixture; it does not
change your agent configuration. The authenticated live check passed for a sourced answer,
a selected-passage revision, and preserved-draft delivery after reconnect. See [OpenAI's non-interactive CLI guide](https://learn.chatgpt.com/docs/non-interactive-mode).

`python3 spike/tools/coop-work-capacity-probe.py` exercises 150 maximum-size results through the
bundled stdio client, encoded response bounds, stable pagination, new submissions, and cursor
isolation after explicit reconnect, using only disposable local state.

The pinned SDK source lives in `Vendor/CefSwift`; `PATCHES.md` records the upstream revision and
profile-path, asynchronous profile startup, and actor-isolation fixes. These preserve isolated
persistent storage across clean builds without modifying SwiftPM checkouts.

## Rust development

The product application is [`rust/crab-app`](rust/crab-app), with the `crabscape` executable. [Rust development instructions](rust/README.md) cover the pinned Cargo dependencies, CEF acquisition, build, package and test commands. The spike retains historical fixtures and receipts. The commands below are retained legacy instructions; Rust development uses the Cargo product path.

## Historical Swift setup

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

./scripts/check.sh                      # engine seam + build + 2373 tests

./scripts/bundle.sh                     # builds dist/CrabScape.app, names it, icons it
open dist/CrabScape.app

./scripts/install-page-smoke.sh         # walks INSTALL.md against the bundle you just built
./scripts/read-only-smoke.sh            # writer + read-only observer, denial and reclaim path
./scripts/local-smoke.sh                # all local acceptance checks against one bundle
./scripts/browser-task-smoke.sh          # read, act, verify, close against a built bundle

# A separate preview bundle for native QA and real quit/relaunch verification:
CRAB_CONFIGURATION=debug CRAB_BUNDLE_PATH=dist/CrabScape-Preview.app ./scripts/bundle.sh
python3 spike/tools/coop-handoff-probe.py --app dist/CrabScape-Preview.app --save-relaunch

# Mixed pane layout, live form preservation, undo and a real restart:
python3 spike/tools/pane-workspace-probe.py --app dist/CrabScape-Preview.app
```

The packaged probe requires the process to exit normally after every successful run. A ten-second
quit timeout fails the check and captures a sample of that disposable process before cleanup.
`--save-relaunch` also verifies saved history and the final draft edit in a second process.

`scripts/bundle.sh` is a wrapper rather than a copy-paste of `swift package cef bundle` because the
icon has to be applied **after** the bundler signs the app, and the bundle then has to be re-signed.
Editing a signed bundle invalidates its seal, and the symptom — "CrabApp is damaged and can't be
opened" — does not point back at the missing step.

Everything it persists lives in `~/Library/Application Support/crab-browser/`.
`workspace.json` contains the browser workspace; `conversations.json` separately contains explicitly
saved nonprivate threads. A single launch can use a disposable directory through `CRAB_SUPPORT_DIR`
for isolated checks.

**To let an agent drive it:**

```sh
swift build --product crab-mcp
# your agent runs .build/debug/crab-mcp and speaks MCP over stdio; it reads
# ~/Library/Application Support/crab-browser/agent-surface.json to find the browser
```

**To drive it from a shell:**

```sh
./scripts/install-cli.sh                  # links crab + crab-mcp into ~/.local/bin
crab mcp                                  # print an mcp.json fragment for your agent
crab tools                                # list the tool catalogue
crab exec list_windows                    # one tool call
crab exec get_tab tab_id=si_… --json
crab exec get_field tab_id=si_… selector='textarea#model'
crab repl                                 # interactive tool calls (60-minute idle lease)
crab repl --idle-timeout 10m              # or --no-idle-timeout
crab status                               # running? which agents are attached? (never takes a slot)
crab exec --read-only list_tabs           # inspect while writers are attached
crab repl --read-only                     # observer session (read:sidebar + read:page)
crab doctor                               # the attached clients, capacity and repair
crab doctor --reclaim                     # SIGTERM the one confirmed crab/crab-mcp client
crab doctor --reclaim --all               # …or every confirmed client
crab doctor --reclaim --pid 1234          # …or one by kernel-reported pid

# In a repl, quote a value that contains spaces:
#   ask_user question="May I enable DevTools?" options='["Yes","No"]'
```

`crab` is a client of the same socket and MCP surface an agent uses; it ships no model and makes no
decisions. Point your own agent at `crab-mcp` (stdio) or at the tier-2 port, and use `crab` when you
want to inspect or script a call.

**Several agents can work at once.** The writer socket serves up to four clients concurrently, each
its own session and its own tabs; `list_tabs` shows the agent space, and a tab another session opened
reports `owned_by_other_session` and refuses actions. A person-shared tab belongs to the session it
was shared with. A fifth connection is refused with the client list and capacity instead of a generic
close. The browser publishes that fact to `agent-status.json` next to `agent-surface.json` (mode
`0600`, no token, no page content). `crab status` shows `clients: N/4`; `crab doctor` reads both files
**without connecting**, and is healthy below capacity; `crab doctor --reclaim` signals a single
kernel-confirmed `crab`/`crab-mcp` client, and requires `--all` or `--pid` when several are attached.
It never signals the browser.

The repeatable acceptance check for that path launches a scratch app, attaches a repl, proves a second
`crab exec` works alongside it, reclaims, and proves the next call succeeds:

```sh
./scripts/doctor-smoke.sh
```

Native surfaces have a live check — a page-triggered file chooser and an HTTP auth challenge are
reported by `get_surfaces`, refuse page work with their own ID, and are cancellable without choosing
a file or supplying a credential:

```sh
CRAB_BUNDLE=dist/CrabScape.app ./scripts/native-surfaces-smoke.sh
```

The hidden-model path has its own live check — a 15 KB textarea, a password refusal, a byte-identical
round-trip, one `input`/`change` per event, an honest `verified: false`, and an audit file with a
digest rather than the value:

```sh
./scripts/field-smoke.sh
```

The frame path has a live check too — same-origin and cross-origin frames, frame-scoped text and
field writes, and a click on a button inside a cross-origin iframe:

```sh
./scripts/frame-smoke.sh
```

Full-page capture has its own check — a 3× viewport page, a 30 000 px page clamped and marked, and
the page’s `innerHeight` restored after the override:

```sh
./scripts/fullpage-smoke.sh
```

CDP honesty has a live check — no client, an attached TCP client, and a departed client:

```sh
./scripts/cdp-honesty-smoke.sh
```

The VAN-shaped surface-only regression — create, read, write, verify and delete a hidden 15 KB
model, a cross-origin frame, and a tall page, all without CDP:

```sh
./scripts/van-surface-smoke.sh
```

**To let an agent reach it over a port** (tier 2 — a token is required):

```sh
CRAB_AGENT_HTTP=1 open dist/CrabScape.app
# the address is published to agent-surface.json as agentHTTPAddress/agentHTTPPort;
# the token is shown once in Settings → Agent access, and is never written to disk
```

The listener binds `127.0.0.1` only, off by default, and says so in the Agent panel's
**Connection and tab controls** sheet while it is on — with a live client count and a switch that
ends every session and revokes the token. `crab status` reports the same listener and client facts.

**To give an agent a smaller catalogue** (opt-in, the ten core verbs — `list_tabs`, `open_tab`,
`navigate`, `get_page_text`, `get_element_handles`, `click`, `fill`, `press_key`,
`wait_for_load_state`, `wait_for_navigation`):

```sh
CRAB_AGENT_CATALOGUE=slim open dist/CrabScape.app
# the full catalogue is the default; any value other than exactly `slim` keeps it
```

**To let Playwright or Puppeteer drive it** (unauthenticated — see below):

```sh
CRAB_CDP=1 open dist/CrabScape.app
# the port is published to ~/Library/Application Support/crab-browser/DevToolsActivePort
```

## Historical Swift module layout

The dependency graph *is* the architecture, and it is enforced rather than documented:

```
EngineBridge   the seam. No CEF, no product logic. Keeps the engine swap a backend change.
BaseKit        the domain: spaces, tabs, archive, history, downloads, commands, undo
UI             design system + the AppKit bridges
Features       the product surfaces
AgentSurface   MCP tools, policy, audit. Only the executables depend on it, so it can be removed
CefEngine      the ONLY module that may import CEF
CrabApp        composition root — the one place that picks an engine
```

The legacy Swift graph was checked with:

```sh
./scripts/check.sh      # fails if anything above the seam imports CEF; then builds; then tests
```

An agent may put a file into a page only from
`~/Library/Application Support/crab-browser/agent-uploads/`, and only after the person grants
`upload:file`; it names the file, never a path. The native file chooser remains person-owned.

On a host with tool search (Claude Code, OpenAI, Copilot), the catalogue is deferred and crab marks
a five-tool core — `get_cooperation`, `list_tabs`, `get_page_text`, `get_element_handles`, `click` —
as always loaded, so the first turn does not require a search. The slim profile remains the answer
for a host with no tool search at all.

`check.sh` is deliberately **offline**: no app launch, no network, no GUI. The blocking
real-browser tier is separate — `.github/workflows/browser.yml` runs on every PR and push to
`main`, builds a disposable debug bundle, runs the existing boundary smoke, and runs
`browser-task-smoke.sh`: a local page is read, clicked, verified by re-reading, a file from the
person's upload inbox is put into a file input, the native chooser is declined, the tab is closed,
and the run is checked for leaked tabs, processes and page text. It is blocking, has no retries, and typically takes about
ten minutes against a 30-minute job ceiling.

## The docs

| File | What it holds |
|---|---|
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | The engine decision and its rationale, the domain model, and an **as-built** note per milestone |
| [`AGENT-SURFACE.md`](AGENT-SURFACE.md) | The agent contract: locked decisions, the tool catalogue, the transport tiers, and the safety model |
| [`ROADMAP.md`](ROADMAP.md) | Milestones M0–M7, what is done, what is a known gap, and the blockers |
| [`PIPELINE.md`](PIPELINE.md) | Pipeline rules and historical slice specifications; scheduling lives in the master plan |
| [`TERMINAL-PANEL.md`](TERMINAL-PANEL.md) | The terminal's investigation: where it lives (dock, not pane), the pinned dependency and the toolchain gate, the safety boundary, the measured risks, and the T0–T5 slices |
| [`HANDOVER.md`](HANDOVER.md) | Subsystem reference: running it, invariants, historical inventory and risks |
| [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md) | A second pair of eyes on the agent boundary: what held, and the two High findings still open (SR-1, SR-2) |
| [`FIELD-NOTES.md`](FIELD-NOTES.md) | An hour of an external agent actually using it, including three things that cost real time and one measured security finding |
| [`FIELD-NOTES-5.md`](FIELD-NOTES-5.md) | A two-hour VAN Targeted Email session over CDP: what held, the socket holder nobody could see, and the page verbs the surface lacked |
| [`FIELD-NOTES-6.md`](FIELD-NOTES-6.md) | Two days of VAN and HubSpot campaign work over CDP: the quoted-value gap in the repl, a compact status, and the repeat findings that became WS-I |
| [`MASTER-PLAN.md`](MASTER-PLAN.md) | **Sole active execution plan:** checked baseline, browser gate, ordered remaining work, decisions and handover |
| [`rust/README.md`](rust/README.md) | Primary Rust/Rune product build, pinned CEF packaging, checks and bounded acceptance |
| [`PLAN-HISTORY.md`](PLAN-HISTORY.md) | Preserved previous master plan and historical task contracts; not an active queue |
| [`INSTALL.md`](INSTALL.md) | The stranger's install and first-run page: source build or release, Gatekeeper, connecting one agent, troubleshooting, uninstall |
| [`RELEASE-THREAT-MODEL.md`](RELEASE-THREAT-MODEL.md) | The F5 release review gate: every endpoint, entitlement, network call and persisted field a release ships |
| [`.plan/field-notes-5.md`](.plan/field-notes-5.md) | The WS-G task contracts and acceptance evidence derived from session 5 |
| [`.plan/field-notes-6.md`](.plan/field-notes-6.md) | The WS-I triage: what session 6 found, what was already built, and what is deliberately deferred |
| [`.plan/read-only-client.md`](.plan/read-only-client.md) | I3 as built: the second read-only socket, the one-writer property, the policy test, and the live evidence |
| [`.plan/frames-oopif.md`](.plan/frames-oopif.md) | The S10 measurement: a cross-origin OOPIF is listed, script-reachable and clickable on the pinned CEF |
| [`.plan/page-sessions.md`](.plan/page-sessions.md) | The per-page chat design: one durable session per page, explicit shared context, and the reclaim-policy change |
| [`.plan/e1-controller-per-window.md`](.plan/e1-controller-per-window.md) | The E1 design note: one shared workspace, one controller per window, and the command-routing rules |
| [`.plan/kitesurf.md`](.plan/kitesurf.md) | The Kitesurf assessment: why the Workers-based engine is not a candidate here, and the two slices it leaves — agent-observable parity harness (KIT-01) and agent-authority destination guard (KIT-02) |
| [`SIGNING.md`](SIGNING.md) | The signing blocker and the entitlement decisions |

## Open decisions and blockers

1. **Signing.** This machine has **no valid codesigning identity**, so the app cannot be sandboxed,
   cannot use the real keychain, and cannot be distributed. The team and the account role are settled;
   it is a two-minute certificate step with a long tail. Decided and since done, deliberately ordered
   first: a real **bundle identifier** — `com.chesterhillsolutions.crabscape`, in
   `Sources/CrabApp/cefapp.json` (it used to be the plugin default, `com.cefswift.crabapp`) — before the
   certificate work, because changing it later invalidates keychain
   groups and passkeys. Everything downstream — sandboxing, persistent keychain grants, shipping — is
   waiting on it.
2. **The vanishing window is closed, with one loose end left honestly recorded.** Two mechanisms were
   reproduced and each fixed by measurement: *closing a tab* tore down the window CEF was hosting
   (`CefEngineTab.close` now detaches the view before closing it), and *⌃⌘F* destroyed the window
   irrecoverably — and macOS persisted that state, so every later launch came up windowless. The
   window was made non-fullscreenable at the time. It is full-screenable again: the command targets the
   controller's own window instead of `NSApp.keyWindow`, and the live `FullScreenSmoke` records the same
   window visible before, during and after the round trip. A **third** occurrence was seen once and is
   still unexplained: 35 s with no window, then it returned on its own. All of it is written up in
   `ROADMAP.md`.
3. **A decision that is genuinely open:** what an agent is allowed to do to a *page*, versus to the
   browser. The policy engine and grants are in; the confirmation step for irreversible actions is
   specified but not built, and it should stay that way until there is a verb that needs it.

## A note on how this is written

The docs in here say "unverified" a lot, and that is deliberate. Every substantive claim is paired
with how it was checked, and things that were *not* checked say so. Several genuine defects were
found only by running the thing and looking — a duplicate Undo menu, a dead `⌘L`, three settings
that persisted but nothing read, and a published address that nothing was listening on — and each
one is recorded with the reasoning rather than quietly fixed. A browser that silently drives the
wrong process, or lies about what it can do, is worse than one that admits the gap.
