#!/usr/bin/env bash
#
# The console half of the hard gate: no error-level output from the app or the page it rendered.
#
#   hillclimb/console-gate.sh hillclimb/runs/<label>/app.log
#
# Deliberately narrow patterns. A gate that fires on normal CEF chatter is a gate people learn to
# ignore, which is worse than no gate. Each pattern names a class of failure the person would see:
# a page exception, a CEF runtime error, a fatal, or a crashed helper.
set -uo pipefail

LOG="${1:-}"
[ -n "$LOG" ] && [ -f "$LOG" ] || { echo "usage: hillclimb/console-gate.sh <app.log>" >&2; exit 2; }

PATTERNS=(
    'Uncaught '
    'Unhandled '
    'ERROR:'
    'FATAL'
    'SEVERE'
    'Fatal error:'
    'assertion failed'
    'Publishing changes from within view updates'
    'Modifying state during view update'
    'Invalid frame dimension'
    'NSInternalInconsistencyException'
)

matches=0
for pattern in "${PATTERNS[@]}"; do
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [ -n "${CRAB_CONSOLE_EXCLUDE:-}" ] && printf '%s\n' "$line" | grep -Eq -- "$CRAB_CONSOLE_EXCLUDE"; then
            continue
        fi
        printf '%s\n' "$line"
        matches=$((matches + 1))
    done < <(grep -F -- "$pattern" "$LOG" 2>/dev/null | head -20)
done

if [ "$matches" -gt 0 ]; then
    printf '\nconsole gate: %d matching line(s)\n' "$matches" >&2
    exit 1
fi
echo "console gate: clean"
