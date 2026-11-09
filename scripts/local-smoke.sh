#!/usr/bin/env bash
#
# Every local acceptance check, against one built bundle.
#
#   ./scripts/local-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Local.app ./scripts/local-smoke.sh
#
# These are the checks that do not need a Developer ID certificate, a notary profile or a hosted
# feed: the agent surface, the page verbs, the two-window/install path, the read-only observer, the
# boundary and CDP honesty. Each script launches its own scratch app and never touches the real
# support directory.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

BUNDLE="${CRAB_BUNDLE:-dist/CrabScape.app}"
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
failures=0

[ -x "$BUNDLE/Contents/MacOS/CrabApp" ] || {
    printf 'local-smoke: no app at %s (run ./scripts/bundle.sh first)\n' "$BUNDLE" >&2
    exit 1
}

for smoke in doctor field file-value field-notes-9-10 native-surfaces van-surface frame fullpage install-page read-only cdp-honesty run browser-task capacity; do
    step "$smoke"
    if ! CRAB_BUNDLE="$BUNDLE" "./scripts/$smoke-smoke.sh"; then
        failures=$((failures + 1))
    fi
done

step "release boundary"
if ! CRAB_BUNDLE="$BUNDLE" ./scripts/release-boundary-smoke.sh; then
    failures=$((failures + 1))
fi

printf '\n'
if [ "$failures" -gt 0 ]; then
    printf '\033[31mLOCAL SMOKE FAILED\033[0m — %d check(s)\n' "$failures" >&2
    exit 1
fi
printf '\033[32mLOCAL SMOKE PASSED\033[0m — %s\n' "$BUNDLE"
