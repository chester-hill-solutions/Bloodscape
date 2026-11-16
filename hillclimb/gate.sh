#!/usr/bin/env bash
#
# Every hard gate for one iteration, in one command.
#
#   hillclimb/gate.sh iter-3-after          # a candidate change
#   hillclimb/gate.sh baseline --baseline   # the baseline capture (no change to scope-check)
#
# Order matters: scope first (a four-file change is out of the loop and never gets built), then the
# repo's own gates, then the console gate on the capture run's log. Results go to
# `hillclimb/runs/<label>/gate.json`, which the ledger quotes verbatim.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

LABEL="${1:-}"
MODE="${2:-}"
[ -n "$LABEL" ] || { echo "usage: hillclimb/gate.sh <label> [--baseline]" >&2; exit 2; }
RUN="hillclimb/runs/$LABEL"
[ -d "$RUN" ] || { echo "no capture run at $RUN — capture before gating" >&2; exit 2; }

failures=()

echo "== scope =="
FILES="$(hillclimb/snapshot.sh changed || true)"
if [ "$MODE" = "--baseline" ]; then
    echo "   baseline: scope gate skipped"
elif [ -z "$FILES" ]; then
    echo "   no changed files — an iteration with no diff is not an iteration" >&2
    failures+=("scope: empty diff")
else
    printf '   %s\n' $FILES
    COUNT=$(printf '%s\n' "$FILES" | wc -l | tr -d ' ')
    if [ "$COUNT" -gt 3 ]; then
        failures+=("scope: $COUNT files changed, max is 3")
    fi
fi

echo "== repo gates (${CRAB_HILLCLIMB_GATE:-./scripts/check.sh}) =="
if sh -c "${CRAB_HILLCLIMB_GATE:-./scripts/check.sh}" >"$RUN/gate-check.log" 2>&1; then
    echo "   pass"
    CHECK="pass"
else
    echo "   FAIL — tail:" >&2
    tail -25 "$RUN/gate-check.log" >&2
    failures+=("check.sh failed")
    CHECK="fail"
fi

echo "== console =="
if hillclimb/console-gate.sh "$RUN/app.log" >"$RUN/console-gate.log" 2>&1; then
    echo "   pass"
    CONSOLE="pass"
else
    tail -10 "$RUN/console-gate.log" >&2
    failures+=("console gate")
    CONSOLE="fail"
fi

/usr/bin/python3 - "$RUN" "$LABEL" "$MODE" "$CHECK" "$CONSOLE" "${failures[@]-}" <<'PY'
import json, sys, time
run, label, mode, check, console, *failures = sys.argv[1:]
failures = [f for f in failures if f]
result = {
    "label": label,
    "mode": "baseline" if mode == "--baseline" else "iteration",
    "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "ok": not failures,
    "check": check,
    "console": console,
    "failures": failures,
}
json.dump(result, open(run + "/gate.json", "w"), indent=2, sort_keys=True)
print("\n" + ("GATES PASSED" if result["ok"] else "GATES FAILED: " + "; ".join(failures)))
PY
