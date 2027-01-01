#!/bin/sh
# Run from the directory prepared with context.sh. Tags must be private and new.
set -eu
sdk=${1:?SDK image}
carrier=${2:?new binary carrier tag}
if docker image inspect "$carrier" >/dev/null 2>&1; then echo "tag in use" >&2; exit 1; fi
docker image inspect "$sdk" --format '{{.Id}}'
sha256sum -c SOURCE.sha256 >/dev/null
sha256sum SOURCE.sha256 Cargo.lock upstream.lock
docker build --network=none --progress=plain --build-arg SDK="$sdk" \
    -f wpe/Dockerfile -t "$carrier" .
docker image inspect "$carrier" --format '{{.Id}}'
