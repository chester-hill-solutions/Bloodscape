# Running the headless browser on a VM

The image in `Dockerfile` is the supported VM artifact. It runs Chromium headless
as a non-root user and publishes the agent endpoint under `/data`. Headed mode is
opt-in (`--headed` or `CRAB_HEADLESS_HEADED=1`): the image ships Xvfb and the
entrypoint starts a virtual display, so no physical display server is needed.

## Install

The image is published, so a VM installs without building anything:

```sh
# install or upgrade; keeps /data
CRAB_HEADLESS_DATA=/srv/crab-data sh install.sh
```

The GHCR package is private; the organization currently disables public
packages. Two supported ways in:

- **A workflow in a repository with package access** (for example
  `cf-opencode`, which has Read) pulls with its `GITHUB_TOKEN` and
  `permissions: packages: read`. This is the keyless path.
- **Any other host** logs in once with a token that has `read:packages`:

```sh
echo "$GHCR_TOKEN" | docker login ghcr.io -u <github-user> --password-stdin
docker pull ghcr.io/chester-hill-solutions/crab-headless:v0.1.0
```

Pin a digest or a release tag for anything long-lived; `latest` moves.

`install.sh` pulls `ghcr.io/chester-hill-solutions/crab-headless:latest`,
creates the data directory as `0700`, replaces the container with the hardening
below, waits for the health check and prints the probe result
(`{"result":"ok","tools":28}`).

Two details that the script handles and a hand-rolled `docker run` will not:
Chromium's profile singleton lock is cleared before each start (a recreated
container has a new hostname, so a stale lock reads as "in use by another
computer"), and `HOME=/tmp` is set so an arbitrary uid still has a home for
Chromium's support directories.

The container runs as **you** by default (your uid/gid owns `/data`, so no root
and no sudo are needed); as root it uses the image's `10001:10001` instead.
Override with `CRAB_HEADLESS_UID` / `CRAB_HEADLESS_GID`.

Knobs: `CRAB_HEADLESS_IMAGE`, `CRAB_HEADLESS_DATA`, `CRAB_HEADLESS_NAME`,
`CRAB_HEADLESS_MEMORY`, `CRAB_HEADLESS_CPUS`, `CRAB_HEADLESS_ARGS`
(e.g. `"--allow-sensitive https://bank.example"`). Headed browsing is
`--headed` in `CRAB_HEADLESS_ARGS` or `CRAB_HEADLESS_HEADED=1`; identity is
`CRAB_LOCALE`, `CRAB_TIMEZONE`, `CRAB_USER_AGENT` and `CRAB_PROXY`. The profile is
`/data/chromium`, so cookies and logins survive container replacement. A stale
Chromium singleton lock left by a killed container is cleared on the next start;
a lock held by a live Chromium on the same host refuses the launch. Headed
Chromium needs more memory than headless; keep the 4 GiB default or raise it. `sh install.sh --uninstall`
removes the container and keeps the data.

Agent mode keeps at least one tab open and reclaims **inactive** tabs after 30
minutes without use. Override with `--idle-tab-secs N`; `--idle-tab-secs 0`
disables reclamation. The active tab is never reclaimed. For example, add
`--idle-tab-secs 900` to `CRAB_HEADLESS_ARGS` to use a 15-minute idle window.

Compose, if the host already uses it:

```sh
docker compose -f rust/crab-headless/docker-compose.yml up -d
```

Either path runs the same hardened container: `--read-only` image, `--tmpfs
/tmp` (noexec), the invoking user, `--memory 4g`, `--cpus 2`,
`--pids-limit 512`, `--init`, `--restart unless-stopped`, and `/data` as the
only writable path. The endpoint is a Unix socket under `/data`, so nothing is
published on the network.

## Build from source (development)

```sh
docker build -f rust/crab-headless/Dockerfile -t crab-headless .
mkdir -p /srv/crab-data
docker run -d --name crab-headless \
  --restart unless-stopped --init \
  --user 10001:10001 \
  --memory 4g --cpus 2 --pids-limit 512 \
  --read-only --tmpfs /tmp:rw,noexec,nosuid,size=512m \
  -v /srv/crab-data:/data \
  crab-headless
```

A source build takes minutes on a 4-core VM and needs the Rust toolchain inside
the builder stage. CI publishes the same image from `main` and from `v*` tags,
so production hosts should pull rather than build.

On Docker Desktop for macOS the support directory is a virtiofs mount, and Unix
sockets may be refused there. For a local headed test use the container's tmpfs
(`--support-dir /tmp/crab`) and keep only the token on the mounted volume; a
Linux VM volume does not have this limitation.

`/data` holds the discovery file (`rust-agent-headless.json`), the audit log, the
Chromium profile/cache, and `run-<pid>/read.sock`.

On a Linux VM use a host directory on a local filesystem (ext4/xfs) for the bind
mount. On Docker Desktop for macOS, a bind mount is a virtiofs share and **cannot
hold a Unix socket**; use a named volume there instead:

```sh
docker volume create crab-data
docker run -d --name crab-headless -v crab-data:/data crab-headless
# inspect from another container with -v crab-data:/data
```

## Health and shutdown

```sh
crab-headless --check --support-dir /srv/crab-data   # inside the container
docker kill --signal TERM crab-headless
docker logs --tail 20 crab-headless
```

Remote clients can use an SSH tunnel to the loopback bridge:

```sh
# inside the container: crab-headless ... --tcp 127.0.0.1:7777
ssh -L 7777:127.0.0.1:7777 vm
# then point the MCP client at 127.0.0.1:7777
```

TCP is loopback-only by default. To require token authentication, provide
`--tcp-token-file /run/secrets/crab-headless-tcp-token` alongside `--tcp`.
The token file must be a regular non-symlink file, mode `0600` or stricter, and
contain at least 16 bytes (optionally followed by one newline). Clients send
`AUTH <token>\n` first and receive `{"auth":"ok"}\n` on success. Keep the token
out of command-line arguments and logs; mount its file read-only into the
container and make it readable by the container's effective uid.

Binding to a non-loopback address additionally requires
`--tcp-allow-remote`, for example:

```text
--tcp 0.0.0.0:7777 --tcp-token-file /run/secrets/crab-headless-tcp-token --tcp-allow-remote
```

This flag does not provide TLS. Do not publish the port directly to an
untrusted network: use TLS, WireGuard, or SSH outside a trusted private network.
Docker port publishing is also required if clients connect from outside the
container network.

Sensitive origins are refused unless the operator passes
`--allow-sensitive https://host` at launch.

The service handles SIGTERM by stopping the endpoint and killing Chromium. Check
that no helper process survives:

```sh
pgrep -af 'chrome|chromium'   # must not show this container's processes
```

## Qualification checklist

- [ ] `docker run --rm ... crab-headless --once --url 'data:text/html,<h1>vm</h1>' --png /data/shot.png`
      exits 0 and `/data/shot.png` starts with the PNG signature.
- [ ] Agent mode writes `rust-agent-headless.json` within 15 s and the scope is
      `headless-agent-browser`.
- [ ] A client on the VM mounts `/data`, connects to the socket, reads
      `get_active_context`, navigates, fills a form and captures a PNG.
- [ ] A second client can read while the first waits for an absent selector.
- [ ] `docker exec <container> crab-headless --probe --support-dir /data` prints
      `{"result":"ok","tools":28}`.
- [ ] SIGTERM exits within 10 s; restart reuses `/data` and leaves no stale socket.
- [ ] `--check` returns 0 while running and nonzero after shutdown.
- [ ] The TCP bridge refuses a non-loopback bind and works through an SSH tunnel.
- [ ] Memory stays under the container limit on a 10-tab navigation loop.

## Security

### Container vs VM isolation

- The container is the isolation boundary. Chromium runs with `--no-sandbox`
  because this non-root container does not configure a Chromium-compatible user
  namespace; the image also disables the setuid sandbox. The browser process
  therefore relies on the container's kernel boundary, non-root uid, read-only
  filesystem, resource ceilings and restricted writable `/data`/`/tmp` for
  protection. Do not run it privileged or share the host's namespaces.
- Containers share the host kernel and are not a substitute for a VM. The
  container boundary limits filesystem, process and resource access, but a
  Chromium/kernel escape can reach the host. Use a separate microVM or VM for
  untrusted browsing, mutually untrusted tenants, or workloads requiring a
  stronger kernel boundary; do not rely on `--no-sandbox` as renderer
  isolation.
- The endpoint grants page actions (navigate, fill, upload) as well as reads;
  there is no read-only headless mode. Run it where the agent is meant to act.
- Keep the data directory `0700` and owned by the uid the container runs as. A
  world-traversable `/data` lets any local user talk to the browser agent.
- The socket is `0600` in a `0700` run directory. Do not expose `/data` to
  untrusted users.
- No TCP listener is published by default. Token auth is not encryption;
  `--tcp-allow-remote` still needs TLS, WireGuard, or SSH outside a trusted
  private network.
- Mount `/data` read-write only for the browser user; audit files are digest-only.

## Resource bounds

The headless implementation currently enforces these per-process/per-tab
bounds:

- 12 open tabs maximum; inactive tabs are reclaimed after the configured idle
  period.
- Page-text responses are capped at 32 KiB per chunk (with offsets for further
  text); fill text is capped at 32 KiB.
- Normalized PNG screenshot payloads are capped at 8 MiB before base64 encoding.
- Console history keeps 200 entries per tab; download history keeps 50 entries.
- Upload files are limited to 1 MiB.
- Up to 4 MCP socket clients and 8 TCP bridge clients are served concurrently.

These limits bound retained history and responses, not the memory a website may
consume while Chromium renders it; the container memory and CPU limits remain
important.

## systemd on a VM

`crab-headless.service.example` is a concise systemd wrapper for the same
hardened container configuration used by `install.sh`. Copy it to
`/etc/systemd/system/crab-headless.service`, adjust the image/data paths and
uid/gid, then run:

```sh
systemctl daemon-reload
systemctl enable --now crab-headless
```

The Docker health check runs `--check`; the more complete
`docker exec crab-headless crab-headless --probe --support-dir /data` command
verifies the MCP tool surface.
