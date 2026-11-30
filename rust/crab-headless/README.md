# crab-headless — a display-less CrabScape browser for VMs

`crab-headless` runs a real Chromium in headless mode, keeps the page rendered
(off-screen pixels included), and publishes the CrabScape own-tab agent surface
over the same MCP contract as the desktop app. There is no Rune UI and no AppKit;
the binary is Linux-first but runs on macOS for development.

## Run it

On a Linux host the published image is the supported install:

```sh
CRAB_HEADLESS_DATA=/srv/crab-data sh rust/crab-headless/install.sh
```

It pulls the image, prepares `/data`, runs the hardened container and prints the
probe. Building from source is the development path; see `VM.md`.

```sh
cargo build -p crab-headless
crab-headless --agent --support-dir ./agent-data --url about:blank
```

The service writes `rust-agent-headless.json` beside the support directory and
a `0600` Unix socket under `<support>/run-<pid>/read.sock`. Point an MCP client
at the discovery file. `capabilities` reports **28 executable tools** (27
implemented tools plus `capabilities`: sidebar reads, tab lifecycle, navigation
and non-blocking waits, page text, DOM outline, console/dialog ring, element
handles, frame discovery and frame-scoped reads/actions, click/click_at/fill/
press_key/select_option/scroll/scroll_into_view, viewport/full-page screenshots,
`list_downloads` and bounded `upload_file`). Remaining desktop-only catalogue
verbs are not implemented here and return a typed `state_unavailable`.

One-shot smoke (navigate, read text, write a PNG):

```sh
crab-headless --once --url 'data:text/html,<h1>hello</h1>' --png shot.png
```

Shared core journey (the same script the windowed CEF adapter runs):

```sh
crab-headless --journey --support-dir ./agent-data
```

It navigates a self-contained `data:` page, reads text, lists handles, clicks
the button, re-reads (the title must become `Pressed`), goes to a second page and
steps back and forward over it (the body text must match each time), captures a
PNG and closes the tab, then prints a JSON receipt and exits non-zero if any
step failed. The
script lives in `crab-browser-core::journey`. It runs on the headless engine only:
the desktop shell's equivalent harness (`crabscape --core-journey`) was retired with
CDP in R10 OSR-8, because a windowed CEF browser can no longer drive scripted page
actions. Desktop interaction is covered by the OSR agent provider and its live
receipts.

Use `--chrome PATH` or `CRAB_CHROME` when Chromium is not at a default path.
`--sandbox` keeps Chromium's sandbox; the container path runs with
`--no-sandbox` because a non-root container usually has no user namespace.

Remote access is loopback-only: `--tcp 127.0.0.1:7777` writes `tcp.json` and
bridges the Unix MCP socket over loopback. Use an SSH tunnel from the client
(`ssh -L 7777:127.0.0.1:7777 vm`); the bridge refuses a non-loopback bind.

Sensitive origins are refused unless explicitly allowed at launch, for example
`--allow-sensitive https://www.chase.com`. This is the headless approval
channel: an operator decision recorded at launch, not a per-action prompt.

## Container

```sh
docker build -f rust/crab-headless/Dockerfile -t crab-headless .
docker run --rm -v "$PWD/agent-data:/data" crab-headless
```

The image is Debian + Chromium. `/data` is the support volume: discovery,
audit (`rust-agent-audit.jsonl`), Chromium profile/cache and the agent socket.
Run the client on the VM with the same `/data` mount, or proxy the socket.

The Chromium sandbox is disabled inside the container by default; the container
boundary is the isolation boundary. Do not expose the socket to untrusted
users. A future TCP transport must add authentication before it is published.

## Limits

- Viewport is fixed at 1280×800 with DPR 1 via CDP emulation.
- At most 12 tabs, 32 KiB per fill, 8 MiB per returned PNG. JavaScript dialogs are
  dismissed automatically and surfaced in `get_console`, because headless has no person
  to answer them.
- `screenshot` supports viewport and full-page capture and a long-edge
  downscale; CSS sizes are reported for click coordinates.
- Nested-frame actions, panes and profiles UI are not part of the headless service.
  Frame reads, fill and click, downloads and bounded uploads are implemented. Waits are non-blocking, so a long wait on one
  client does not stall another.
- Linux/Chromium is a separate headless backend from the desktop CEF product;
  the wire contract, policy and audit are shared, feature parity is not claimed.

## Eval

Run the repeatable end-to-end task eval against the built binary and a local
Chrome/Chromium executable:

```sh
python3 rust/crab-headless/eval.py \
  --binary rust/target/debug/crab-headless \
  --chrome '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
```

The eval starts and stops `crab-headless --agent`, serves the static fixtures
from `fixtures/` on loopback, and exercises the real MCP Unix socket. It checks
the advertised grants and tools, page navigation and reads, DOM/console/dialog
observations, input and pointer actions, scrolling, dynamic-content waits,
cross-client progress during a long wait, a bounded inline PNG screenshot,
typed refusals for stale/non-editable/invalid inputs, and closing a tab. Use
`--keep` to retain the temporary support directory and service log after a run.
