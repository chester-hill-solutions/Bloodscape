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

step "log hygiene"
# The planted fixture runs first: a gate that has never failed is a gate that has never been tested.
if ! ./scripts/check-log-hygiene.sh --self-test || ! ./scripts/check-log-hygiene.sh; then
    failures=$((failures + 1))
fi

step "release threat model"
# F5's ratchet: a new tool, entitlement, route, network-capable source file or persisted product
# file fails until RELEASE-THREAT-MODEL.md names it. It runs on every push, not only at release,
# so the record cannot drift for a whole cycle.
if ! ./scripts/release-threat-review.sh; then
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
# Build the test bundle explicitly: the two runner processes below use `--skip-build`, and running
# whatever binary happened to exist would report on stale code. A gate that lies is worse than no
# gate.
if ! swift build --build-tests; then
    failures=$((failures + 1))
fi

# The two frameworks run in **separate processes**, not one `swift test`.
#
# XCTest's expectation waiter — `wait(for:)`, and `await fulfillment(of:)` too — parks the main
# thread in a CFRunLoop mode that does not service the main dispatch queue. Swift Testing's
# @MainActor tests are jobs on that queue, so in one mixed process an XCTest wait starves them:
# measured at 20+ seconds of the main thread inside `XCTWaiter`/`mach_msg`, which made unrelated
# deadline tests fail together on CI (#43). Two processes give each runner its own main thread;
# they still run concurrently, so wall time is unchanged.
#
# The output is kept because the next step reads the **executed** count from it. Counting
# declarations is not the same fact: a commented-out `@Test` made the declared count one higher
# than the suite that actually ran, which is exactly the kind of gate that teaches people to
# ignore it.
test_log=$(mktemp "${TMPDIR:-/tmp}/crab-tests.XXXXXX")
swift_log=$(mktemp "${TMPDIR:-/tmp}/crab-swift-tests.XXXXXX")
xctest_log=$(mktemp "${TMPDIR:-/tmp}/crab-xctest.XXXXXX")

swift test --skip-build --enable-swift-testing --disable-xctest > "$swift_log" 2>&1 &
swift_pid=$!
swift test --skip-build --enable-xctest --disable-swift-testing > "$xctest_log" 2>&1 &
xctest_pid=$!

swift_status=0
xctest_status=0
wait "$swift_pid" || swift_status=$?
wait "$xctest_pid" || xctest_status=$?

cat "$swift_log" "$xctest_log" | tee "$test_log"
if [ "$swift_status" -ne 0 ] || [ "$xctest_status" -ne 0 ]; then
    failures=$((failures + 1))
fi
rm -f "$swift_log" "$xctest_log"

step "documented test count"
# The count in README.md was hand-written and went stale (593 and 568 in two places, against the
# 598 that ran). A number a reader trusts and a runner disagrees with is a gate that lies, so the
# executed total is compared against the one README states.
#
# XCTest prints a per-suite line and then the total, so the largest `Executed N tests` is the
# XCTest total. swift-testing prints one `Test run with N tests` line.
xctest=$(grep -oE 'Executed [0-9]+ tests' "$test_log" | grep -oE '[0-9]+' | sort -n | tail -1)
swifttesting=$(grep -oE 'Test run with [0-9]+ tests' "$test_log" | grep -oE '[0-9]+' | tail -1)
documented=$(grep -oE 'engine seam \+ build \+ [0-9]+ tests' README.md | grep -oE '[0-9]+' | head -1)
if [ -z "$xctest" ] || [ -z "$swifttesting" ]; then
    printf 'no test summary in the run output — the count gate cannot report a number\n' >&2
    failures=$((failures + 1))
elif [ "$((xctest + swifttesting))" = "$documented" ]; then
    printf 'README says %s, the run executed %s (%s XCTest + %s swift-testing)\n' \
        "$documented" "$((xctest + swifttesting))" "$xctest" "$swifttesting"
else
    printf 'README says %s, the run executed %s (%s XCTest + %s swift-testing) — update README.md\n' \
        "${documented:-<none>}" "$((xctest + swifttesting))" "$xctest" "$swifttesting" >&2
    failures=$((failures + 1))
fi
rm -f "$test_log"

printf '\n'
if [ "$failures" -gt 0 ]; then
    printf '\033[31mFAILED\033[0m — %d gate(s) failed\n' "$failures" >&2
    exit 1
fi
printf '\033[32mALL GATES PASSED\033[0m\n'
