#!/usr/bin/env bash
#
# The WS-G S12/S13 acceptance check: CDP is off by default, and when it is on the browser reports
# whether a client is actually attached — zero when none, one when a TCP client connects, and zero
# again when it leaves. The agent-facing `capabilities` object says `audited: false` throughout.
#
#   ./scripts/cdp-honesty-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-CDP.app ./scripts/cdp-honesty-smoke.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"
CRAB="${CRAB_CLI:-$APP/Contents/MacOS/crab}"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"
[ -x "$CRAB" ] || fail "no crab at $CRAB"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-cdp.XXXXXX") || fail "could not make a scratch directory"
APP_PID=""
SOCKET_PID=""
cleanup() {
    [ -n "$SOCKET_PID" ] && kill "$SOCKET_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH"
}
trap cleanup EXIT

export CRAB_SUPPORT_DIR="$SCRATCH"
export CRAB_CDP=1

step "launch with CDP on"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    if [ -f "$SCRATCH/agent-surface.json" ] &&
       grep -q '"cdpPort" : [1-9]' "$SCRATCH/agent-surface.json"; then
        break
    fi
    sleep 0.25
done
PORT=$(python3 - "$SCRATCH" <<'PY'
import json, os, sys
try:
    print(json.load(open(os.path.join(sys.argv[1], "agent-surface.json")))["cdpPort"])
except Exception:
    print(0)
PY
)
[ "$PORT" -gt 0 ] || fail "the app did not publish a CDP port"
printf '   app pid %s, cdp port %s\n' "$APP_PID" "$PORT"

step "no client"
"$CRAB" exec capabilities --json >"$SCRATCH/capabilities-none.json"
python3 - "$SCRATCH/capabilities-none.json" <<'PY' || fail "no-client capabilities were not honest"
import json, sys
envelope = json.load(open(sys.argv[1]))
payload = json.loads(envelope["data"])
devtools = payload["unmediated_devtools"]
assert devtools["enabled"] is True, devtools
assert devtools["attached_clients"] == 0, devtools
assert devtools["detection"] == "available", devtools
assert devtools["audited"] is False, devtools
print("   enabled, 0 attached, detection available, audited false")
PY

step "a TCP client attaches"
python3 - "$PORT" <<'PY' &
import socket, sys, time
s = socket.socket()
s.connect(("127.0.0.1", int(sys.argv[1])))
time.sleep(20)
PY
SOCKET_PID=$!
sleep 2
"$CRAB" exec capabilities --json >"$SCRATCH/capabilities-client.json"
python3 - "$SCRATCH/capabilities-client.json" <<'PY' || fail "an attached client was not reported"
import json, sys
payload = json.loads(json.load(open(sys.argv[1]))["data"])
devtools = payload["unmediated_devtools"]
assert devtools["attached_clients"] >= 1, devtools
assert devtools["audited"] is False, devtools
print(f"   {devtools['attached_clients']} attached, audited false")
PY

"$CRAB" doctor --json >"$SCRATCH/doctor-client.json"
python3 - "$SCRATCH/doctor-client.json" <<'PY' || fail "doctor did not report the attached client"
import json, sys
cdp = json.load(open(sys.argv[1]))["status"]["cdp"]
assert cdp["enabled"] is True, cdp
assert cdp["attached_clients"] >= 1, cdp
assert cdp["detection"] == "available", cdp
print("   doctor reports the attached client")
PY

step "the client leaves"
kill "$SOCKET_PID" 2>/dev/null || true
SOCKET_PID=""
sleep 2
"$CRAB" exec capabilities --json >"$SCRATCH/capabilities-after.json"
python3 - "$SCRATCH/capabilities-after.json" <<'PY' || fail "a departed client was still reported attached"
import json, sys
payload = json.loads(json.load(open(sys.argv[1]))["data"])
devtools = payload["unmediated_devtools"]
assert devtools["attached_clients"] == 0, devtools
assert devtools["detection"] == "available", devtools
print("   0 attached again")
PY

printf '\n\033[32mPASS\033[0m — CDP attachment is measured, named, and never falsely all-clear\n'
