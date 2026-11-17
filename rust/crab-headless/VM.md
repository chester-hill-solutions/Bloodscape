# Running the headless browser on a VM

The image in `Dockerfile` is the supported VM artifact. It runs Chromium headless
as a non-root user and publishes the agent endpoint under `/data`.

## Build and run

```sh
docker build -f rust/crab-headless/Dockerfile -t crab-headless .
mkdir -p /srv/crab-data
docker run -d --name crab-headless \
  --restart unless-stopped \
  --user 10001:10001 \
  --memory 2g --cpus 2 --pids-limit 256 \
  --read-only --tmpfs /tmp:rw,noexec,nosuid,size=256m \
  -v /srv/crab-data:/data \
  crab-headless
```

`/data` holds the discovery file (`rust-agent-headless.json`), the audit log, the
Chromium profile/cache, and `run-<pid>/read.sock`. A client on the VM mounts the
same directory and connects to that socket.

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
- [ ] SIGTERM exits within 10 s; restart reuses `/data` and leaves no stale socket.
- [ ] `--check` returns 0 while running and nonzero after shutdown.
- [ ] The TCP bridge refuses a non-loopback bind and works through an SSH tunnel.
- [ ] Memory stays under the container limit on a 10-tab navigation loop.

## Security

- The container is the isolation boundary. Chromium runs with `--no-sandbox`
  because a non-root container normally has no user namespace; do not run this
  image with the host's namespaces or a shared `/data`.
- The socket is `0600` in a `0700` run directory. Do not expose `/data` to
  untrusted users.
- No TCP listener is published. A remote transport needs authentication and TLS
  termination first.
- Mount `/data` read-write only for the browser user; audit files are digest-only.
