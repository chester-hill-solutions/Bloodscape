#!/usr/bin/env bash
#
# Capture every fixed Harbour state at every fixed viewport for one hill-climb run.
#
#   hillclimb/harbour-capture.sh baseline
#   hillclimb/harbour-capture.sh iter-1-after
#
# One label = one run directory under `hillclimb/runs/`. Refuses to overwrite a label.
# Builds and packages a disposable app, then delegates capture and validation to
# `hillclimb/harbour_capture.py`. The port, viewports, state list and fixture are constants in that
# file; they are part of the ruler (see `hillclimb/harbour-rubric.md`).
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
REPO="$PWD"

LABEL="${1:-}"
if [ -z "$LABEL" ]; then
    echo "usage: hillclimb/harbour-capture.sh <label>" >&2
    exit 2
fi
case "$LABEL" in
    *[!A-Za-z0-9._-]*) echo "label may only contain letters, digits, dot, dash, underscore" >&2; exit 2 ;;
esac

RUN="$REPO/hillclimb/runs/$LABEL"
WORK="$REPO/.cache/crab-rust/hillclimb/$LABEL"
BUNDLE="$WORK/CrabScape-Harbour.app"
SUPPORT="$WORK/profile"
LOG="$WORK/app.log"
EXECUTABLE="crabscape-harbour"

[ ! -e "$RUN" ] || { echo "run '$LABEL' already exists: $RUN" >&2; exit 1; }
if lsof -nP -iTCP:8741 -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port 8741 is already in use; the fixture port is fixed for reproducibility" >&2
    exit 1
fi

export CARGO_HOME="$REPO/spike/rune-cef/.cache/cargo"
export RUSTUP_HOME="$REPO/spike/rune-cef/.cache/rustup"
export PATH="$CARGO_HOME/bin:$PATH"

rm -rf "$WORK"
mkdir -p "$WORK"

echo "== build =="
python3 scripts/build-rust-app.py --profile dev --receipt "$WORK/build.json" \
    >"$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log" >&2; exit 1; }
tail -1 "$WORK/build.log"

echo "== package =="
python3 scripts/package-rust-app.py \
    --build-receipt "$WORK/build.json" \
    --output "$BUNDLE" \
    --support-dir "$SUPPORT" \
    --log-file "$LOG" \
    --disposable \
    --bundle-id "com.chesterhillsolutions.crabscape.hillclimb-$LABEL" \
    >"$WORK/package.log" 2>&1 || { tail -30 "$WORK/package.log" >&2; exit 1; }
tail -1 "$WORK/package.log"

# A unique executable name keeps macOS accessibility and `pgrep` pointed at this build only.
mv "$BUNDLE/Contents/MacOS/crabscape" "$BUNDLE/Contents/MacOS/$EXECUTABLE"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXECUTABLE" "$BUNDLE/Contents/Info.plist"
codesign --force --deep --sign - "$BUNDLE" >/dev/null 2>&1

pkill -x "$EXECUTABLE" 2>/dev/null || true
sleep 1

echo "== capture =="
python3 hillclimb/harbour_capture.py \
    --app "$BUNDLE" \
    --support "$SUPPORT" \
    --log "$LOG" \
    --run "$RUN" \
    --label "$LABEL"

cp "$WORK/build.log" "$RUN/build.log"
echo "run written to $RUN"
