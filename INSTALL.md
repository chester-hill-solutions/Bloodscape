# Install CrabScape

CrabScape is a macOS browser built around an agent surface: the person browses in a **Personal**
profile, an AI agent works in a separate **Agent** profile, and a tab is shared with the agent only
when the person says so. It ships no model and needs no account.

This page is the stranger's path: install it, launch it, and connect one agent. Every command here
was run against a locally built bundle on macOS 14.5 before it was written down.

## What you can install today

**There is no public notarized download yet.** That is the A1 item in
[`MASTER-PLAN.md`](MASTER-PLAN.md): it needs the publisher's Developer ID certificate and a
notarytool profile. Two paths exist:

- **Build from source** — works today, and is what this page validates. Takes one build.
- **Install a release** — the steps are below and apply once a notarized zip is published.

Do not install a build from an unknown mirror. A development build is signed with an Apple
*Development* certificate, so Gatekeeper rejects it on another Mac; the source path avoids asking
anyone to weaken Gatekeeper.

## Requirements

| | |
|---|---|
| macOS | **14 Sonoma or later** (the bundle declares `LSMinimumSystemVersion` 14.0) |
| Toolchain | Xcode 16 or newer with the Swift 6 toolchain, for the source build |
| Disk | About 2 GB free; the first build downloads the pinned CEF runtime into `.cef/` |
| Network | First build only. The app itself makes no request until you ask it to |

## Build from source

```sh
git clone https://github.com/chester-hill-solutions/crab-browser.git
cd crab-browser
./scripts/bundle.sh
open dist/CrabScape.app
```

The first run of `bundle.sh` downloads the pinned CEF distribution and compiles the app; later runs
are incremental. It finishes by printing `Ready — open "dist/CrabScape.app"`.

The app bundle carries its own command-line client, so nothing else has to be installed:

```sh
dist/CrabScape.app/Contents/MacOS/crab version
```

If you want `crab` on your `PATH`, `./scripts/install-cli.sh` symlinks `crab` and `crab-mcp` into
`~/.local/bin` and prints the `PATH` line to add.

## Install a release

1. Download `CrabScape-<version>.zip` and, if the release publishes one, check its SHA-256 against
   the feed before opening it (`shasum -a 256 CrabScape-<version>.zip`).
2. Unzip it and drag **CrabScape.app** to `/Applications`.
3. Open it normally. A notarized release passes Gatekeeper; if macOS says it cannot verify the app,
   do **not** disable Gatekeeper — the build is not the published artifact. A development build can
   be opened once with right-click → **Open**, or from **System Settings → Privacy & Security →
   Open Anyway**, and that is the honest difference between a local build and a release.
4. Confirm what Gatekeeper sees:

   ```sh
   spctl -a -vv /Applications/CrabScape.app
   ```

   A published release answers `accepted` with a `Developer ID Application` origin. A development
   build answers `rejected` with `origin=Apple Development: …`; that is expected, and it is why the
   source build is the supported path today.

## First run

The first launch opens one window with the **Personal** space and an **Agent** space beside it. An
inline card explains the split: *Personal is yours. Agent is where an AI agent works, in its own
profile.* Dismissing the card is remembered in settings; **Set up an agent** opens the Agent
section's setup.

Where things live, so nothing is a mystery later:

| Path | What it holds |
|---|---|
| `~/Library/Application Support/crab-browser/` | workspace, history, downloads, settings, conversations, page sessions, audit log |
| `~/Library/Application Support/crab-browser/agent.sock` | the local agent socket (mode `0600`) |
| `~/Library/Application Support/crab-browser/agent-surface.json` | where `crab` finds the socket and host pid |
| `~/Library/Application Support/crab-browser/agent-status.json` | who currently holds the socket |

There is no account, no telemetry, and no bundled model. Crash reports are local and opt-in.

## Connect one agent

### Check the surface first, with no client at all

The bundled CLI speaks the same socket and MCP surface an agent uses. This is the fastest way to
prove the app is healthy before touching a client configuration:

```sh
CRAB="/Applications/CrabScape.app/Contents/MacOS/crab"   # or dist/CrabScape.app/… for a source build

"$CRAB" doctor
"$CRAB" exec capabilities
"$CRAB" exec open_tab url=https://example.com
"$CRAB" exec list_tabs
```

`crab doctor` reads the discovery and status files **without taking the client slot**. A healthy
browser with no client reports:

```
browser:   pid 38931, started 2026-10-29 19:53 (8s ago)
socket:    …/agent.sock — mode 0600, inode 1253851683
status:    schema 1, listener listening
client:    none
repair:    none — the browser is healthy.
```

Then drive one page. Use the `tab_id` from `list_tabs` (it starts `tb_`):

```sh
"$CRAB" exec wait_for_navigation tab_id=tb_…
"$CRAB" exec get_page_text tab_id=tb_…
```

`wait_for_navigation` returns evidence — `url`, `title`, `is_loading`, `timed_out`,
`observed_at` — and `get_page_text` returns the rendered text plus `bytes`, `truncated`, `title`
and `url`. Nothing here needs a model or an API key.

### Connect an MCP client

1. In CrabScape, open the **Agent** section and choose **Set up an agent** (or **Connect an agent**
   once the first-run card is gone).
2. Choose the client you use — **Claude Desktop**, **Codex**, **Cursor**, or **Another MCP app** —
   and copy the configuration the panel shows. It names the bundled `crab-mcp` and the support
   directory, so no `PATH` lookup is involved.
3. Paste it where that client keeps local MCP servers:

   | Client | File |
   |---|---|
   | Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` |
   | Cursor | `~/.cursor/mcp.json` |
   | Codex | `~/.codex/config.toml` (or the directory shown in the panel) |

   The entry looks like this, with your home directory in the `env` value:

   ```json
   {
     "mcpServers": {
       "crab-browser": {
         "command": "/Applications/CrabScape.app/Contents/MacOS/crab-mcp",
         "env": { "CRAB_SUPPORT_DIR": "/Users/<you>/Library/Application Support/crab-browser" }
       }
     }
   }
   ```

4. Fully quit and reopen the client, start a new chat, and ask it to call `capabilities`. It should
   report the server `crab-browser` and its grant.

**Several agents at once.** The socket serves up to four clients concurrently; each connection is its
own session and owns the tabs it opens. A tab another session opened is visible but reports
`owned_by_other_session` and refuses actions, and a person-shared tab belongs to the session it was
shared with, so two agents cannot drive one page by accident. A fifth connection is refused with the
client count and capacity; close one, attach with `--read-only`, or run
`crab doctor --reclaim --all` (or `--pid <pid>`) to free confirmed `crab`/`crab-mcp` clients. The
browser is never the process that gets signalled.

## Updates

**Check for Updates** in the command bar or the app menu reads the feed the release publisher
configured. A development build has no feed and says so instead of guessing a URL.

A release feed can publish a SHA-256. When it does, **Download & Install** verifies the download
against that digest, requires the new bundle to be this app's identifier, a newer version and
signed by the same Apple team, then replaces the app and relaunches. A feed without a digest only
offers the download page, because the app cannot verify what it would install.

## Troubleshooting

| Symptom | What it means | What to do |
|---|---|---|
| “CrabScape is damaged and can’t be opened” | Gatekeeper saw an unsigned or quarantined development build | Build from source, or right-click → Open for a local build. Do not disable Gatekeeper globally |
| `crab: the browser already serves 4 agents (capacity 4)` | Every writer slot is in use | Read the named clients; close one, use `crab exec --read-only`, or `crab doctor --reclaim --all` |
| `crab: no running crab-browser found.` | No discovery file, or the pid in it is gone | Launch CrabScape; `crab doctor` distinguishes “no browser” from “socket unavailable” |
| `crab status` says contended while you only want to look | The writer socket is at capacity or unavailable | `crab status` names the clients; `crab exec --read-only list_tabs` attaches to the observer socket without disturbing them, or reclaim if they are stale |
| Agent connected but a page read is refused | The tab is in the Personal profile and was not shared | Share the tab from the Agent work panel; the boundary is deliberate |
| Nothing works after moving the app | A client config points at the old bundle path | Re-copy the configuration from the Agent section |
| You want a clean slate | The workspace and history live in the support directory | Quit, then move `~/Library/Application Support/crab-browser` aside; relaunch creates a fresh one |

`crab doctor` exit codes: `0` healthy, `1` no live browser, `2` socket unavailable or at capacity,
`3` status sidecar stale. A missing status file is reported as stale/unavailable, never as “no
client”.

## Uninstall

1. Quit CrabScape.
2. Drag **CrabScape.app** to the Trash.
3. Optionally delete `~/Library/Application Support/crab-browser` (this removes the workspace,
   history, downloads, conversations, audit log and settings).
4. Remove the `crab-browser` entry from any MCP client configuration you added.

## Verify this page against a build

The walk above is also a script, so the page cannot quietly drift from the app:

```sh
CRAB_BUNDLE=dist/CrabScape.app ./scripts/install-page-smoke.sh
```

It launches a throwaway workspace, checks the two profiles, runs `doctor`, lists capabilities, opens
and reads `example.com`, attaches a `repl` and proves a second `crab exec` works alongside it, then
reclaims and quits. It prints `INSTALL PAGE PASSED` or the first step that disagreed.

## What this page does not promise

- A public download. That waits on the Developer ID certificate and notarization (A1).
- A purchase, license or trial. That waits on the commercial decision (DEC-2/C1).
- Telemetry. The product's trust story is opt-in and content-free; nothing is collected today.
