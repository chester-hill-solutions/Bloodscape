#!/bin/sh
# Install, upgrade or remove the headless CrabScape service on a Linux host.
#
#   curl -fsSL <release>/install.sh | sh          # install or upgrade
#   sh install.sh --uninstall                     # remove the container, keep data
#
# Nothing is built here: the image is pulled, the data directory is created with
# the permissions the service expects, and the container runs with the hardening
# from VM.md. Repeat the command to upgrade in place; /data is never removed.
#
# Environment (all optional):
#   CRAB_HEADLESS_IMAGE   image reference (default ghcr.io/chester-hill-solutions/crab-headless:latest)
#   CRAB_HEADLESS_DATA    host data directory (default /srv/crab-data)
#   CRAB_HEADLESS_NAME    container name (default crab-headless)
#   CRAB_HEADLESS_MEMORY  memory limit (default 4g)
#   CRAB_HEADLESS_CPUS    cpu limit (default 2)
#   CRAB_HEADLESS_UID     uid the container runs as (default: you, or 10001 as root)
#   CRAB_HEADLESS_GID     gid the container runs as (default: your group, or 10001 as root)
#   CRAB_HEADLESS_ARGS    extra arguments for crab-headless (e.g. "--allow-sensitive https://bank.example")
#   CRAB_HEADLESS_HEADED  "1" runs headed Chromium on the image's Xvfb display
#   CRAB_LOCALE           stable BCP47 locale for the browser (e.g. en-CA)
#   CRAB_TIMEZONE         stable IANA timezone (e.g. America/Toronto)
#   CRAB_USER_AGENT       explicit user agent
#   CRAB_PROXY            egress proxy (http/https/socks4/socks5)
set -eu

IMAGE=${CRAB_HEADLESS_IMAGE:-ghcr.io/chester-hill-solutions/crab-headless:latest}
DATA=${CRAB_HEADLESS_DATA:-/srv/crab-data}
NAME=${CRAB_HEADLESS_NAME:-crab-headless}
MEMORY=${CRAB_HEADLESS_MEMORY:-4g}
CPUS=${CRAB_HEADLESS_CPUS:-2}
ARGS=${CRAB_HEADLESS_ARGS:-}

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

have docker || die "docker is not installed"

if [ "${1:-}" = "--uninstall" ]; then
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    printf 'removed container %s; %s was kept\n' "$NAME" "$DATA"
    exit 0
fi

# Run as the invoking user so /data needs no root: mkdir makes it ours, and the
# container writes as the same uid. As root, use the image's baked user instead.
if [ "$(id -u)" -eq 0 ]; then
    RUN_UID=${CRAB_HEADLESS_UID:-10001}
    RUN_GID=${CRAB_HEADLESS_GID:-10001}
else
    RUN_UID=${CRAB_HEADLESS_UID:-$(id -u)}
    RUN_GID=${CRAB_HEADLESS_GID:-$(id -g)}
fi

mkdir -p "$DATA"
chmod 700 "$DATA"
if [ "$(id -u)" -eq 0 ]; then
    chown "$RUN_UID:$RUN_GID" "$DATA"
fi

# Replace the container, keeping /data. The old one may be mid-request, so stop
# it first and only then remove it.
docker rm -f "$NAME" >/dev/null 2>&1 || true

# The discovery file and run directory belong to the container that just
# stopped. A leftover discovery file would refuse the next start (the app only
# replaces it when its socket is gone, which a fresh image does for itself).
rm -f "$DATA/rust-agent-headless.json"
rm -rf "$DATA"/run-* 2>/dev/null || true

# Chromium leaves a singleton lock in the profile. A recreated container gets a
# new hostname, so a leftover lock reads as "in use by another computer" and
# Chromium refuses to start. Clear it before every run.
find "$DATA" -maxdepth 2 -name 'Singleton*' -delete 2>/dev/null || true

# Every flag here is deliberate: the image is read-only, /tmp is a small noexec
# tmpfs, the user is the image's own, and memory/pid ceilings keep one browser
# from taking the host down. /data is the only writable path.
# shellcheck disable=SC2086
docker run -d --name "$NAME" \
    --restart unless-stopped --init \
    --user "$RUN_UID:$RUN_GID" \
    --memory "$MEMORY" --cpus "$CPUS" --pids-limit 512 \
    --read-only --tmpfs /tmp:rw,noexec,nosuid,size=512m \
    -e HOME=/tmp \
    -e CRAB_HEADLESS_HEADED="${CRAB_HEADLESS_HEADED:-0}" \
    -e CRAB_LOCALE="${CRAB_LOCALE:-}" \
    -e CRAB_TIMEZONE="${CRAB_TIMEZONE:-}" \
    -e CRAB_USER_AGENT="${CRAB_USER_AGENT:-}" \
    -e CRAB_PROXY="${CRAB_PROXY:-}" \
    -v "$DATA:/data" \
    "$IMAGE" --agent --support-dir /data --chrome /usr/bin/chromium --url about:blank $ARGS \
    >/dev/null

# Wait for the health check to say the endpoint is up, then prove the tool set.
attempt=0
while [ "$attempt" -lt 30 ]; do
    status=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$NAME" 2>/dev/null || echo missing)
    [ "$status" = "healthy" ] && break
    attempt=$((attempt + 1))
    sleep 2
done

if [ "$status" != "healthy" ]; then
    printf 'the service did not become healthy (status: %s)\n' "$status" >&2
    docker logs --tail 20 "$NAME" >&2 || true
    exit 1
fi

probe=$(docker exec "$NAME" crab-headless --probe --support-dir /data 2>/dev/null || true)
printf 'probe:   %s\n' "$probe"
printf 'socket:  %s/run-*/read.sock\n' "$DATA"
printf 'discovery: %s/rust-agent-headless.json\n' "$DATA"
printf 'tunnel:  ssh -L 7777:127.0.0.1:7777 <user>@<host>   (needs --tcp 127.0.0.1:7777)\n'
