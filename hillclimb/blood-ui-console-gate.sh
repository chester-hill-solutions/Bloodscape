#!/usr/bin/env bash
#
# Console half of the hard gate for the Blood native workspace surface.
# Deliberately narrow patterns: an error-level AppKit/WebKit failure or an Auto Layout constraint
# failure in the app log fails the run.
set -uo pipefail

LOG="${1:-}"
[ -n "$LOG" ] && [ -f "$LOG" ] || { echo "usage: hillclimb/blood-ui-console-gate.sh <app.log>" >&2; exit 2; }

PATTERNS=(
    'Uncaught '
    'Unhandled '
    'Unable to simultaneously satisfy constraints'
    'NSInternalInconsistencyException'
    'Fatal error:'
    'assertion failed'
    'ERROR:'
    'FATAL'
    'SEVERE'
    'Invalid frame dimension'
)

matches=0
for pattern in "${PATTERNS[@]}"; do
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf '%s\n' "$line"
        matches=$((matches + 1))
    done < <(grep -F -- "$pattern" "$LOG" 2>/dev/null | head -20)
done

if [ "$matches" -gt 0 ]; then
    printf '\nconsole gate: %d matching line(s)\n' "$matches" >&2
    exit 1
fi
echo "console gate: clean"
