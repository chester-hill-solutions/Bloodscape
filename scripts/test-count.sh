#!/usr/bin/env bash
#
# Print the number of tests in this repo — derived from the sources, not remembered.
#
# The count is not a vanity metric: it was *wrong* in README.md (two different stale numbers
# written down by hand, 593 and 568, against 598 that actually ran), which is the same failure
# mode as a gate that lies. So it is computed here and README points at this script.
#
# Two frameworks, counted the way each one declares a test:
#   * XCTest        — one `func test…` per case
#   * swift-testing — one `@Test` per case, at the start of a line
# A swift-testing case is named `func someName()`, so it never matches `func test…`: the two
# predicates are disjoint and cannot double-count the same declaration. The leading-whitespace
# anchor excludes a `@Test` that appears inside a comment; one such line made the declared count
# one higher than the suite that actually ran.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

xctest=$(grep -rhoE 'func test[A-Za-z0-9_]*' Tests --include='*.swift' | wc -l | tr -d ' ')
swifttesting=$(grep -rhoE '^[[:space:]]*@Test\b' Tests --include='*.swift' | wc -l | tr -d ' ')

if [ "${1:-}" = "--verbose" ]; then
    printf 'XCTest:        %s\n' "$xctest"
    printf 'swift-testing: %s\n' "$swifttesting"
fi
printf '%s\n' "$((xctest + swifttesting))"
