#!/usr/bin/env bash
#
# The WS-G S0 acceptance check, runnable by someone who did not write the code.
#
#   ./scripts/doctor-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Doctor.app ./scripts/doctor-smoke.sh
#
# It launches the app against a throwaway support directory and proves the doctor states that do
# not need CDP: healthy with no clients, healthy with a client attached, a second `crab exec` working
# alongside that client, reclaim, and healthy again. It never touches the real support directory and
# never signals anything but the test repl it started.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"
CRAB="${CRAB_CLI:-$APP/Contents/MacOS/crab}"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"
[ -x "$CRAB" ] || fail "no crab at $CRAB"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-doctor.XXXXXX") || fail "could not make a scratch directory"
APP_PID=""
HOLDER_PID=""
REPL_FIFO=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$HOLDER_PID" ] && kill "$HOLDER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH"
}
trap cleanup EXIT

export CRAB_SUPPORT_DIR="$SCRATCH"
DISCOVERY="$SCRATCH/agent-surface.json"
STATUS="$SCRATCH/agent-status.json"

step "launch"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    [ -f "$DISCOVERY" ] && [ -f "$STATUS" ] && break
    sleep 0.25
done
[ -f "$DISCOVERY" ] || fail "the app never published $DISCOVERY"
[ -f "$STATUS" ] || fail "the app never published $STATUS"
printf '   app pid %s, scratch %s\n' "$APP_PID" "$SCRATCH"

step "healthy"
"$CRAB" doctor >"$SCRATCH/doctor-healthy.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/doctor-healthy.txt"; fail "healthy doctor exited $code, expected 0"; }
grep -q "clients:    none" "$SCRATCH/doctor-healthy.txt" || fail "healthy report did not say 'clients: none'"
printf '   exit 0, clients none\n'

step "a second agent alongside a repl"
# A FIFO with a writer we control keeps the repl's stdin open without leaving a `tail` orphan.
# The repl is started first and blocks on the FIFO's read open; opening the write end here releases
# both sides, so the repl sees a live writer and connects normally.
REPL_FIFO="$SCRATCH/repl.in"
mkfifo "$REPL_FIFO" || fail "could not create the repl FIFO"
"$CRAB" repl <"$REPL_FIFO" >"$SCRATCH/repl.log" 2>&1 &
HOLDER_PID=$!
exec 3>"$REPL_FIFO"
for _ in $(seq 1 40); do
    grep -q '"stdio_clients"' "$STATUS" 2>/dev/null && break
    sleep 0.25
done
grep -q '"stdio_clients"' "$STATUS" || fail "the repl never appeared in $STATUS"

# The point of the multi-client change: a one-shot call is accepted while a repl holds a slot.
"$CRAB" exec capabilities >"$SCRATCH/alongside.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/alongside.txt"; fail "exec alongside a repl exited $code, expected 0"; }
printf '   exec works while the repl is attached\n'

"$CRAB" doctor >"$SCRATCH/doctor-held.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/doctor-held.txt"; fail "doctor with a client exited $code, expected 0"; }
# The one-shot `exec` above may still be closing when the next status snapshot is taken. Wait for
# the settled count rather than asserting a moment of eventual consistency.
settled=1
for _ in $(seq 1 20); do
    "$CRAB" doctor >"$SCRATCH/doctor-held.txt" 2>&1
    code=$?
    if [ "$code" -eq 0 ] && grep -q "clients:    1/4" "$SCRATCH/doctor-held.txt" \
       && grep -q "crab repl" "$SCRATCH/doctor-held.txt"; then
        settled=0
        break
    fi
    sleep 0.25
done
[ "$settled" -eq 0 ] || { cat "$SCRATCH/doctor-held.txt"; fail "doctor never reported the settled client count"; }
printf '   exit 0, client named\n'

step "reclaim"
HOLDER_PID=$(sed -n 's/.*"peer_pid" : \([0-9][0-9]*\).*/\1/p' "$STATUS" | head -1)
[ -n "$HOLDER_PID" ] || fail "the status record did not carry a peer pid"
"$CRAB" doctor --reclaim --yes >"$SCRATCH/reclaim.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/reclaim.txt"; fail "reclaim exited $code, expected 0"; }
grep -q "socket is free" "$SCRATCH/reclaim.txt" || { cat "$SCRATCH/reclaim.txt"; fail "reclaim did not report a free socket"; }
printf '   reclaimed pid %s\n' "$HOLDER_PID"
HOLDER_PID=""

step "healthy again"
"$CRAB" exec capabilities >"$SCRATCH/after.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/after.txt"; fail "exec after reclaim exited $code, expected 0"; }
"$CRAB" doctor >"$SCRATCH/doctor-after.txt" 2>&1
code=$?
[ "$code" -eq 0 ] || { cat "$SCRATCH/doctor-after.txt"; fail "doctor after reclaim exited $code, expected 0"; }
printf '   exec and doctor both succeed\n'

printf '\n\033[32mPASS\033[0m — status, coexistence, doctor and reclaim all behaved\n'
