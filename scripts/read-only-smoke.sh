#!/usr/bin/env bash
#
# WS-I I3 acceptance: a read-only observer can inspect the browser while the writer holds the socket.
#
#   ./scripts/read-only-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-ReadOnly.app ./scripts/read-only-smoke.sh
#
# It launches a scratch app and proves, in order:
#   1. the read socket is published, mode 0600, and a reader works with no writer;
#   2. a reader can list tabs while a writer repl holds the writer socket;
#   3. a mutating call on the reader is denied for the missing capability;
#   4. `crab status` names the writer and, while one is attached, the reader;
#   5. a reader alone is healthy (`doctor` exit 0), not contended;
#   6. killing the writer leaves the reader working.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

BUNDLE="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP="$BUNDLE/Contents/MacOS/CrabApp"
CLI="$BUNDLE/Contents/MacOS/crab"
fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP" ] || fail "no app at $APP (run ./scripts/bundle.sh first)"
[ -x "$CLI" ] || fail "no crab at $CLI"

SUPPORT=$(mktemp -d "${TMPDIR:-/tmp}/crab-read-only.XXXXXX")
APP_PID=""
WRITER_SHELL=""
READER_SHELL=""
cleanup() {
    [ -n "$WRITER_SHELL" ] && kill "$WRITER_SHELL" 2>/dev/null
    [ -n "$READER_SHELL" ] && kill "$READER_SHELL" 2>/dev/null
    pkill -f "$SUPPORT" 2>/dev/null
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill -TERM "$APP_PID" 2>/dev/null
        for _ in $(seq 1 40); do
            kill -0 "$APP_PID" 2>/dev/null || break
            sleep 0.25
        done
        kill -9 "$APP_PID" 2>/dev/null
    fi
    rm -rf "$SUPPORT"
}
trap cleanup EXIT

run() { CRAB_SUPPORT_DIR="$SUPPORT" "$CLI" "$@"; }
status_json() { run status --json; }
client_pid() {
    status_json | python3 -c '
import json, sys
report = json.load(sys.stdin)
client = report.get("client") or {}
print(client.get("pid") or "")
'
}
reader_pid() {
    status_json | python3 -c '
import json, sys
report = json.load(sys.stdin)
client = report.get("read_only_client") or {}
print(client.get("pid") or "")
'
}
writer_attached() { [ -n "$(client_pid)" ]; }
reader_attached() { [ -n "$(reader_pid)" ]; }
writer_gone() { [ -z "$(client_pid)" ]; }
reader_gone() { [ -z "$(reader_pid)" ]; }

wait_for() {
    local description="$1"; shift
    for _ in $(seq 1 120); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.25
    done
    fail "timed out waiting for $description"
}

step "launch a fresh workspace"
CRAB_SUPPORT_DIR="$SUPPORT" "$APP" > "$SUPPORT/app.log" 2>&1 &
APP_PID=$!
wait_for "the discovery file" test -f "$SUPPORT/agent-surface.json"
READ_SOCKET=$(python3 -c '
import json, sys
print(json.load(open(sys.argv[1])).get("readOnlySocketPath", ""))
' "$SUPPORT/agent-surface.json")
[ -n "$READ_SOCKET" ] || fail "the browser published no readOnlySocketPath"
[ -S "$READ_SOCKET" ] || fail "the published read-only socket does not exist"
MODE=$(stat -f '%Lp' "$READ_SOCKET")
[ "$MODE" = "600" ] || fail "the read-only socket is mode $MODE, expected 600"
printf '   %s (mode %s)\n' "$READ_SOCKET" "$MODE"

step "a reader works with no writer"
run exec --read-only list_tabs > "$SUPPORT/reader.txt" 2>&1 || fail "reader list_tabs failed"
grep -q '"count"' "$SUPPORT/reader.txt" || fail "reader list_tabs returned no count"

step "a writer holds the slot; the reader still lists tabs"
( sleep 60 | CRAB_SUPPORT_DIR="$SUPPORT" "$CLI" repl > "$SUPPORT/writer.log" 2>&1 ) &
WRITER_SHELL=$!
wait_for "the writer to be named" writer_attached
WRITER_PID=$(client_pid)
[ -n "$WRITER_PID" ] || fail "status did not name the writer"
printf '   writer pid %s\n' "$WRITER_PID"

run exec --read-only list_tabs > "$SUPPORT/reader-held.txt" 2>&1 || fail "reader failed while the writer held the slot"
grep -q '"count"' "$SUPPORT/reader-held.txt" || fail "reader returned no count while the writer held the slot"
# The one-shot reader above may still be in the status snapshot; wait for the slot to clear so the
# named reader below is the repl, not the departing exec.
wait_for "the one-shot reader to leave" reader_gone

step "a mutating call on the reader is denied before dispatch"
DENIED_STATUS=0
run exec --read-only open_tab url=https://example.com > "$SUPPORT/denied.txt" 2>&1 || DENIED_STATUS=$?
[ "$DENIED_STATUS" -ne 0 ] || fail "the reader was allowed to open a tab"
# Two honest refusals are correct here. The app's boundary denies the call and names
# `act:tabs(own)`; since the read-only catalogue filters mutating verbs (#18), the client also
# refuses an unadvertised `open_tab` before dispatch. Neither is a pass we should hide: an
# advertised mutating verb would be the bug.
if grep -q "act:tabs(own)" "$SUPPORT/denied.txt"; then
    printf '   %s\n' "$(head -1 "$SUPPORT/denied.txt")"
elif grep -q "Unknown tool: open_tab" "$SUPPORT/denied.txt"; then
    printf '   open_tab is not advertised to a reader; the client refused it before dispatch\n'
else
    fail "the reader was refused, but not with a denial or an unadvertised tool"
fi

step "status names the writer and a reader"
( sleep 60 | CRAB_SUPPORT_DIR="$SUPPORT" "$CLI" repl --read-only > "$SUPPORT/reader-repl.log" 2>&1 ) &
READER_SHELL=$!
wait_for "the reader to be named" reader_attached
READER_PID=$(reader_pid)
[ -n "$READER_PID" ] || fail "status did not name the reader"
run status > "$SUPPORT/status-both.txt"
for _ in $(seq 1 40); do
    if grep -q "clients:    1/4" "$SUPPORT/status-both.txt" \
       && grep -q "readers:    1/4" "$SUPPORT/status-both.txt"; then
        break
    fi
    sleep 0.25
    run status > "$SUPPORT/status-both.txt"
done
grep -q "clients:    1/4" "$SUPPORT/status-both.txt" || { cat "$SUPPORT/status-both.txt"; fail "status lost the writer"; }
grep -q "readers:    1/4" "$SUPPORT/status-both.txt" || { cat "$SUPPORT/status-both.txt"; fail "status lost the reader"; }
grep -q "crab repl" "$SUPPORT/status-both.txt" || fail "status did not name the client"
printf '   writer %s, reader %s\n' "$WRITER_PID" "$READER_PID"

step "killing the writer leaves the reader healthy and working"
kill "$WRITER_PID" 2>/dev/null
wait_for "the writer to disappear" writer_gone
run doctor > "$SUPPORT/doctor.txt" 2>&1
DOCTOR_STATUS=$?
[ "$DOCTOR_STATUS" -eq 0 ] || fail "doctor exited $DOCTOR_STATUS with only a reader attached"
grep -q "the browser is healthy" "$SUPPORT/doctor.txt" || fail "doctor did not report healthy"
printf '   doctor exit 0 with the reader still attached\n'

kill "$READER_PID" 2>/dev/null
wait_for "the reader to disappear" reader_gone
run exec --read-only list_tabs > "$SUPPORT/after.txt" 2>&1 || fail "the read socket stopped working after the writer died"
grep -q '"count"' "$SUPPORT/after.txt" || fail "the reader returned no count after the writer died"
printf '   the read socket still works after the writer is gone\n'

step "quit"
kill -TERM "$APP_PID"
for _ in $(seq 1 80); do
    kill -0 "$APP_PID" 2>/dev/null || break
    sleep 0.25
done
if kill -0 "$APP_PID" 2>/dev/null; then fail "the app did not quit within 20s"; fi
APP_PID=""

printf '\n\033[32mREAD-ONLY OBSERVER PASSED\033[0m — %s\n' "$BUNDLE"
