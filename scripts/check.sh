#!/usr/bin/env bash
#
# Run every gate that must pass before committing.
#
#   ./scripts/check.sh
#
# Deliberately one command. Gates that live only in CI, or in someone's memory, are gates that
# get skipped — and both of the checks here guard against a *class* of regression rather than a
# specific bug:
#
#   1. engine seam  — nothing above EngineBridge may import CEF (keeps the CEF decision
#                     reversible, ARCHITECTURE.md §1)
#   2. tests        — domain invariants: schema round-trip, migration, undo
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# Xcode's toolchain, so `swift` is the one we expect.
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

failures=0
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

step "engine seam"
if ! ./scripts/check-engine-seam.sh; then
    failures=$((failures + 1))
fi

step "build"
if ! swift build; then
    failures=$((failures + 1))
fi

step "tests"
# No `--skip-build` here on purpose: `swift build` does *not* build test targets, so
# `swift test --skip-build` would run whatever test binary happened to exist and report
# failures from stale code. A gate that lies is worse than no gate.
if ! swift test; then
    failures=$((failures + 1))
fi

printf '\n'
if [ "$failures" -gt 0 ]; then
    printf '\033[31mFAILED\033[0m — %d gate(s) failed\n' "$failures" >&2
    exit 1
fi
printf '\033[32mALL GATES PASSED\033[0m\n'
