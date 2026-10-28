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

step "no ambush"
# The gate and its self-test together: a gate that has never failed is a gate that has never
# been tested, so the planted fixtures run before the build.
if ! ./scripts/no-ambush-selftest.sh; then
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

step "documented test count"
# The count in README.md was hand-written and went stale (593 and 568 in two places, against the
# 598 that ran). A number a reader trusts and a runner disagrees with is a gate that lies, so the
# number is derived from the sources here and compared against the one README states.
derived=$(./scripts/test-count.sh)
documented=$(grep -oE 'engine seam \+ build \+ [0-9]+ tests' README.md | grep -oE '[0-9]+' | head -1)
if [ "$derived" = "$documented" ]; then
    printf 'README says %s, the sources say %s\n' "$documented" "$derived"
else
    printf 'README says %s, the sources say %s — update README.md\n' "${documented:-<none>}" "$derived" >&2
    failures=$((failures + 1))
fi

printf '\n'
if [ "$failures" -gt 0 ]; then
    printf '\033[31mFAILED\033[0m — %d gate(s) failed\n' "$failures" >&2
    exit 1
fi
printf '\033[32mALL GATES PASSED\033[0m\n'
