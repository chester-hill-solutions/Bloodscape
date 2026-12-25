#!/usr/bin/env bash
#
# Every hard gate for one Blood native UI hill-climb iteration, in one command.
#
#   hillclimb/blood-ui-gate.sh <label>              # a candidate change
#   hillclimb/blood-ui-gate.sh <label> --baseline   # the baseline capture
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

LABEL="${1:-}"
MODE="${2:-}"
[ -n "$LABEL" ] || { echo "usage: hillclimb/blood-ui-gate.sh <label> [--baseline]" >&2; exit 2; }
RUN="hillclimb/runs/$LABEL"
[ -d "$RUN" ] || { echo "no capture run at $RUN — capture before gating" >&2; exit 2; }

failures=()

echo "== scope =="
FILES="$(hillclimb/blood-ui-snapshot.sh changed || true)"
if [ "$MODE" = "--baseline" ]; then
    echo "   baseline: scope gate skipped"
    SCOPE="skipped"
elif [ -z "$FILES" ]; then
    echo "   no changed files — an iteration with no diff is not an iteration" >&2
    failures+=("scope: empty diff")
    SCOPE="fail"
else
    printf '   %s\n' $FILES
    COUNT=$(printf '%s\n' "$FILES" | wc -l | tr -d ' ')
    if [ "$COUNT" -gt 3 ]; then
        failures+=("scope: $COUNT files changed, max is 3")
        SCOPE="fail"
    else
        SCOPE="pass"
    fi
fi

echo "== repo gates (blood check && blood test && blood lint) =="
if (blood check && blood test && blood lint) >"$RUN/gate-check.log" 2>&1; then
    echo "   pass"
    CHECK="pass"
else
    echo "   FAIL — tail:" >&2
    tail -25 "$RUN/gate-check.log" >&2
    failures+=("repo gate failed")
    CHECK="fail"
fi

echo "== console =="
if hillclimb/blood-ui-console-gate.sh "$RUN/app.log" >"$RUN/console-gate.log" 2>&1; then
    echo "   pass"
    CONSOLE="pass"
else
    tail -10 "$RUN/console-gate.log" >&2
    failures+=("console gate")
    CONSOLE="fail"
fi

/usr/bin/python3 - "$RUN" "$LABEL" "$MODE" "$SCOPE" "$CHECK" "$CONSOLE" "${failures[@]-}" <<'PY'
import json, sys, time
run, label, mode, scope, check, console, *failures = sys.argv[1:]
failures = [f for f in failures if f]
result = {
    "label": label,
    "mode": "baseline" if mode == "--baseline" else "iteration",
    "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "ok": not failures,
    "scope": scope,
    "repoGate": check,
    "console": console,
    "failures": failures,
}
json.dump(result, open(run + "/gate.json", "w"), indent=2, sort_keys=True)
print("\n" + ("GATES PASSED" if result["ok"] else "GATES FAILED: " + "; ".join(failures)))
PY
