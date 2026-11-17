# Running the headless browser on a VM

The image in `Dockerfile` is the supported VM artifact. It runs Chromium headless
as a non-root user and publishes the agent endpoint under `/data`.

## Install

The image is published, so a VM installs without building anything:

```sh
# install or upgrade; keeps /data
CRAB_HEADLESS_DATA=/srv/crab-data sh install.sh
```

The GHCR package is private, so the host must be able to read it once:

```sh
echo "$GHCR_TOKEN" | docker login ghcr.io -u <github-user> --password-stdin
```

Use a token with `read:packages`; the installer prints this hint when a pull is
refused. Making the package public removes the step entirely.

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
(e.g. `"--allow-sensitive https://bank.example"`). `sh install.sh --uninstall`
removes the container and keeps the data.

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

Remote clients use an SSH tunnel to the loopback bridge:

```sh
# inside the container: crab-headless ... --tcp 127.0.0.1:7777
ssh -L 7777:127.0.0.1:7777 vm
# then point the MCP client at 127.0.0.1:7777
```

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

- The container is the isolation boundary. Chromium runs with `--no-sandbox`
  because a non-root container normally has no user namespace; do not run this
  image with the host's namespaces or a shared `/data`.
- The endpoint grants page actions (navigate, fill, upload) as well as reads;
  there is no read-only headless mode. Run it where the agent is meant to act.
- Keep the data directory `0700` and owned by the uid the container runs as. A
  world-traversable `/data` lets any local user talk to the browser agent.
- The socket is `0600` in a `0700` run directory. Do not expose `/data` to
  untrusted users.
- No TCP listener is published. A remote transport needs authentication and TLS
  termination first.
- Mount `/data` read-write only for the browser user; audit files are digest-only.
