# Attaching a harness to CrabScape

For a harness that provisions one browser per conversation: what to run, what
it may assume, and what it must not do. Written against the `v0.1.0` cut and the
receipts in "Measured receipt".

`crab-headless` is the browser service. `crab-mcp` is the stdio MCP client the
harness spawns. They share one wire contract; neither stores page content.

## Artifacts

| Artifact | Status |
|---|---|
| `ghcr.io/chester-hill-solutions/crab-headless` | Private; the organization disables public packages. `crab-browser` has Admin and `cf-opencode` has Read through Manage Actions access, so `cf-opencode` workflows pull with their `GITHUB_TOKEN` (`permissions: packages: read`). Other hosts use a `read:packages` token. Built on each `main` push and `v*` tag (`:latest`, `:sha-…`, tag); `v0.1.0` is the first cut. Pin by digest, not `:latest`. |
| `crab-mcp` binary | `v0.1.0` publishes `crab-mcp-0.1.0-linux-amd64.tar.gz` and a `.sha256` on the GitHub release. `crab-mcp --version` reports `0.1.0`. Release assets follow repository access, so a private-repo checkout needs org credentials; otherwise build from source (`cargo build --release -p crab-mcp --locked`). |
| Discovery contract | `protocol_version: 1`; `scope: headless-agent-browser`; `socket`; `pid`. `crab-mcp` relays and does **not** enforce the version. |

```sh
# A workflow in cf-opencode (package Read): its GITHUB_TOKEN needs packages: read.
docker pull ghcr.io/chester-hill-solutions/crab-headless:v0.1.0

# Any other host: a token with read:packages.
echo "$GHCR_TOKEN" | docker login ghcr.io -u <github-user> --password-stdin
docker pull ghcr.io/chester-hill-solutions/crab-headless:v0.1.0
```

Catalogue check for a version pin: `tools/list` advertises **70 descriptors**;
`capabilities` reports the **28 executable** tools and their names. Compare the
28 names, not `tools/list.length`. Require at least the verbs the turn uses
(`navigate`, `get_page_text`, `screenshot`, `close_tab`, …), and treat a
missing one as "browser unavailable for this conversation", not a hard failure
of admission or settlement.

## Attach

```sh
# Shared support directory (same uid, see below)
crab-mcp --support-dir /absolute/support

# Or the authenticated TCP bridge (different host / no shared filesystem)
crab-mcp --tcp 127.0.0.1:7777 --token-file /absolute/token
```

`--support-dir` defaults to `CRAB_SUPPORT_DIR`, then
`~/Library/Application Support/CrabScape Rust`, then `/data`. Discovery
preference is the newest of `rust-agent-headless.json`,
`rust-agent-interaction.json`, `rust-agent-journey.json` and
`rust-agent-read.json`, so a crashed run cannot shadow a live one. stdout is
reserved for MCP bytes; every diagnostic is on stderr. Exit code `0` for a
normal session, `1` for usage, discovery or connection errors.

The harness's four values map directly: `CRAB_BROWSER_MCP` is the binary,
`CRAB_BROWSER_SUPPORT_DIR` → `--support-dir`, `CRAB_BROWSER_TCP` → `--tcp`,
`CRAB_BROWSER_TOKEN_FILE` → `--token-file`.

## Measured receipt

Attached through `crab-mcp`, one MCP session per row: initialize, `tools/list`,
`capabilities`, navigate a `data:` page, read text, screenshot, download,
`close_tab`, then SIGTERM.

| | Headless (macOS, native) | Headed (macOS, native) | Headed (Linux image, uid 1001) |
|---|---|---|---|
| Discovery | 1,546 ms | 783 ms | 873 ms |
| `crab-mcp --check` | 8 ms, exit 0 | 87 ms, exit 0 | exit 0 from the host mount |
| RSS, all processes | 956 MB | 979 MB | 215 MiB / 7.59 GiB, 36 % CPU |
| Identity | `HeadlessChrome/158`, `America/Toronto`, `en-CA` | `Chrome/158`, `America/Toronto`, `en-CA` | Xvfb display |
| Screenshot | 2,939 B, 400×250 | 8,970 B, 400×250 | 6,959 B (one-shot smoke) |
| Executable / advertised | 28 / 70 | 28 / 70 | 28 / 70 |
| Download | `support/downloads/receipt.txt`, 21 B | same | same |
| SIGTERM | exit 0, no processes, files removed | exit 0, no processes, files removed | CI asserts exit 0, Xvfb and browser gone |

Native RSS sums shared pages, so it is an upper bound. The container number is
Docker's own accounting. The 4 GiB / 2 CPU defaults are ample for headed mode;
`/dev/shm` is not required (`--disable-dev-shm-usage`), but the image needs its
512 MiB `/tmp` tmpfs for Xvfb and Chromium.

Reproduce the native rows:

```sh
cargo build -p crab-headless -p crab-mcp
python3 rust/crab-headless/integration_receipt.py            # headless
python3 rust/crab-headless/integration_receipt.py --headed   # headed
```

## Answers

**1. Is `crab-mcp` a release binary?** Yes for the `v0.1.0` cut:
`crab-mcp-0.1.0-linux-amd64.tar.gz` plus its `.sha256` on the GitHub release.
Release assets follow repository access (the source repo is private), so a
same-org checkout can download them; otherwise build from source. Pin the same
commit as the image and record `crab-mcp --version` plus the `capabilities`
tool list.

**2. Does `--headed` work in the published image?** Yes. The image installs
Xvfb; the entrypoint starts `Xvfb :99` for `--headed` or
`CRAB_HEADLESS_HEADED=1` (also `true`/`yes`, any case) before launching
Chromium, and the smoke passes as a non-root uid (`1001` in CI). Readiness:
wait for discovery, then use `crab-headless --probe --support-dir <dir>` (it
sends MCP `initialize`) or `crab-mcp` + `tools/list`. `crab-mcp --check` only
proves the socket accepts; it does not handshake or prove the renderer is
alive. The service exits `70` if Chromium dies, so a supervisor should restart
and reconnect. A 15 s startup allowance is comfortable (measured 0.8–1.6 s);
30 s covers a cold page load on a slow host.

**3. Which uid owns the support directory?** The browser and the client must
use the **same numeric uid**. The run directory is `0700`, `read.sock` and the
discovery file are `0600`; a group does not help. In a split container, run the
browser as the harness uid (`--user 1001:1001`, `HOME=/tmp`) and pre-create the
volume for that uid. The support directory may be mounted at a different path:
`crab-mcp` rebuilds the `run-<pid>/read.sock` tail under its own mount. Without
a shared filesystem, use TCP instead.

**4. What works on Cloudflare Containers?** Not support-dir mode: there is no
shared host filesystem and no inbound port. Use authenticated TCP over an
outbound tunnel (for example a Cloudflare Tunnel plus Access service token:
`crab-headless --tcp 127.0.0.1:7777 --tcp-token-file …` in the browser
container, `cloudflared access tcp` + `crab-mcp --tcp 127.0.0.1:… --token-file
…` in the harness), or run the browser as a sidecar in the same container
namespace. The TCP bridge has no TLS of its own; terminate it in the tunnel and
keep the bearer token in a `0600` file. **File artifacts are the catch:** TCP
carries MCP but not file bytes, so downloads cannot be retrieved and
`upload_file` cannot be fed unless the harness shares the filesystem. Screenshots
are inline and do work over TCP.

**5. Artifact contract.** `screenshot` returns inline base64 PNG (default long
edge 1200, 8 MiB cap; request `max_pixel_size` to bound it). Downloads land in
`<support>/downloads/<suggested-name>`; `list_downloads` reports name, URL,
state, bytes and path (last 50 in memory), but returns metadata, not bytes.
`upload_file` takes a **plain file name**, not a path: the harness must place the
file in `<support>/agent-uploads/<name>` first (regular file, ≤ 1 MiB, no
symlink or traversal). Both therefore require the shared directory. Return
screenshots to the caller inline; return downloads by reading the shared path
out of band.

**6. Teardown.** SIGTERM/SIGINT is handled: the service stops accepting, closes
the browser with `Browser.close`, removes the discovery file and socket, and
exits `0`. The container entrypoint forwards the signal, waits for that cleanup,
then stops Xvfb. `docker stop` therefore exits `0`; `SIGKILL` exits `137` and
can leave a stale socket file, which the next start now detects by refused
connection and replaces (socket, run directory and discovery) before binding.
Exit codes: `0` clean, `1` startup/usage/endpoint error, `70` Chromium exited.
A stale discovery file is safe to overwrite only when its socket refuses; never
delete a live one.

**7. Isolation.** One support directory is one browser and one profile. A
second live endpoint in the same directory is refused (discovery is created
exclusively); separate directories have separate sockets, audit logs, cookies
and Chromium profiles. Isolation is filesystem permissions, not a sandbox
between uids. The audit log is `<support>/rust-agent-audit.jsonl` (`0600`,
append-only; 200 entries in memory, no file truncation — rotate it externally).
It records tool, timestamp, transport, outcome (`allowed`/`denied`/`failed`)
and digest-only arguments, never page content.

**8. Startup and resources.** See the receipt: 0.8–1.6 s to discovery natively,
873 ms in the image; ~215 MiB in the container and under 1 GB native (summed
RSS). Budget 1 GiB per idle conversation; headed adds the window and Xvfb, not
a second Chromium. The 4 GiB / 2 CPU container defaults are enough.

**9. Failure semantics.** Missing discovery or stale socket → `crab-mcp` exits
`1` with a stderr reason (the socket may be gone or refusing). Wrong/missing TCP
token → the bridge answers `unauthorized` and closes; the client exits `1`.
Chromium crash → the service exits `70`; the harness should restart it, which is
safe because the stale discovery is replaced. Absence of the browser should
degrade to the ordinary toolset; none of these failures block admission.

**10. What to pin.** The image digest (not `latest`) and the `crab-mcp` source
commit/version. Assert `capabilities` exposes 28 tools including the verbs the
turn needs; `tools/list` alone is 70 descriptors. The discovery
`protocol_version` is 1.

**11. Is there an in-band close/restart tool?** No. `close_tab` closes a tab;
`browser` lifecycle is the process contract (SIGTERM / container stop). The
harness owns provisioning, restart and profile retention.

**12. `--allow-sensitive`.** A launch-time operator list of exact origins
(`scheme://host[:port]`, repeat the flag), not a per-call approval. A sensitive
URL outside the list returns `confirmation_required`; an allowed one proceeds.
Calls (including refusals) are audited with `allowed`/`denied`/`failed`; there is
no interactive approval step in headless mode. List only origins whose session
you intend to let the agent use unattended.

## Must not

- Run two browsers on one support directory, or share it between conversations.
- Assume the client can read a `0700` directory owned by a different uid, or
  that a group grants socket access.
- Mount the support directory over Docker Desktop's virtiofs and expect a Unix
  socket to work (use a Linux volume, tmpfs, or TCP).
- Treat `tools/list` count (70) as executable capability (28), or treat a
  screenshot as a download/file artifact.
- Publish the TCP bridge directly on a public interface or pass the token in
  argv; the bridge has no TLS.
