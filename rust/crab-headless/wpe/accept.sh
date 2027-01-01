#!/bin/sh
# Run in a disposable container with neither network nor host mounts.
set -eu
vm=${1:?VM image}
carrier=${2:?WPE binary carrier}
mode=${3:?headless or headed}
tmp=$(mktemp -d)
src= dst=
trap 'if [ -n "$dst" ]; then docker rm -f "$dst" >/dev/null; fi; if [ -n "$src" ]; then docker rm "$src" >/dev/null; fi; rm -rf "$tmp"' EXIT
src=$(docker create --pull=never --network=none "$carrier" /unused)
for path in /usr/local/bin/crab-headless /usr/local/bin/crab-mcp /test-wpe.py /SOURCE.sha256 /guest.sh /supervise.py /boot.sh; do
    docker cp "$src:$path" "$tmp/"
done
sha256sum "$tmp"/crab-* "$tmp"/test-wpe.py "$tmp"/SOURCE.sha256
dst=$(docker create --pull=never --network=none --memory=5g --cpus=3 "$vm" sh /extra/boot.sh "$mode")
docker cp "$tmp" "$dst:/extra"
docker start -a "$dst" >"$tmp/log" 2>&1 || { tail -80 "$tmp/log"; exit 1; }
tr -d '\r' <"$tmp/log" >"$tmp/serial"
sed -n '/^WPE_GUEST_BEGIN/,$p' "$tmp/serial"
grep -qx 'WPE_GUEST_PASS' "$tmp/serial"
grep -qx 'WPE_REAPED no_children=1 rc=0' "$tmp/serial"
grep -qx 'WPE_MISSING_RUNTIME_EXIT 127' "$tmp/serial"
