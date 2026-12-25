#!/usr/bin/env bash
#
# Build and capture the Blood native workspace window for one hill-climb label.
#
#   hillclimb/blood-ui-capture.sh baseline
#   hillclimb/blood-ui-capture.sh blood-ui-iter-1-after
#
# One label = one run directory under hillclimb/runs/; refuses to overwrite a label.
# Builds crab.app.main, delegates capture/validation to hillclimb/blood_ui_capture.py, and publishes
# PNGs + manifest.json + run.json only after validation succeeds.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
REPO="$PWD"

LABEL="${1:-}"
if [ -z "$LABEL" ]; then
    echo "usage: hillclimb/blood-ui-capture.sh <label>" >&2
    exit 2
fi
case "$LABEL" in
    *[!A-Za-z0-9._-]*) echo "label may only contain letters, digits, dot, dash, underscore" >&2; exit 2 ;;
esac

RUN="$REPO/hillclimb/runs/$LABEL"
WORK="$REPO/.cache/crab-blood-ui-hillclimb/$LABEL"
OUT="$WORK/out"
BINARY="$WORK/crab-hillclimb"

[ ! -e "$RUN" ] || { echo "run '$LABEL' already exists: $RUN" >&2; exit 1; }
if lsof -nP -iTCP:8751 -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port 8751 is already in use; the fixture port is fixed for reproducibility" >&2
    exit 1
fi
if lsof -nP -iTCP:8759 -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port 8759 must be closed for the error state but something is listening" >&2
    exit 1
fi
if pgrep -f 'Contents/MacOS/crab-hillclimb-bin' >/dev/null 2>&1; then
    echo "another CrabScape hill-climb capture process is running; quit it before capturing" >&2
    exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK" "$OUT"

echo "== build =="
if ! blood build crab.app.main -o "$BINARY" >"$WORK/build.log" 2>&1; then
    echo "build failed; tail:" >&2
    tail -30 "$WORK/build.log" >&2
    exit 1
fi
tail -1 "$WORK/build.log"

echo "== capture =="
set +e
python3 hillclimb/blood_ui_capture.py \
    --binary "$BINARY" \
    --work "$WORK" \
    --out "$OUT" \
    --label "$LABEL"
STATUS=$?
set -e

mkdir -p "$RUN"
cp "$WORK/build.log" "$RUN/build.log"
[ -f "$OUT/app.log" ] && cp "$OUT/app.log" "$RUN/app.log" || : > "$RUN/app.log"
[ -f "$OUT/manifest.json" ] && cp "$OUT/manifest.json" "$RUN/manifest.json"
[ -f "$OUT/run.json" ] && cp "$OUT/run.json" "$RUN/run.json"

if [ "$STATUS" -ne 0 ]; then
    echo "capture/validation failed; partial audit written to $RUN" >&2
    exit 1
fi

cp "$OUT/"*.png "$RUN/"
rm -rf "$WORK"
echo "run written to $RUN"
