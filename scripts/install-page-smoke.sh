#!/usr/bin/env bash
#
# Walk the INSTALL.md first-run path against a real bundle.
#
#   ./scripts/install-page-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Install.app ./scripts/install-page-smoke.sh
#
# The page tells a stranger to launch the app, run `crab doctor`, open a tab, wait for it, read it,
# and — if the socket is held — reclaim it. This script performs exactly those steps in a throwaway
# support directory, so the page cannot drift from the build without a red gate.
#
# It never touches the real support directory and never needs network beyond example.com.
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

[ -x "$APP" ] || fail "no executable at $APP (build one with ./scripts/bundle.sh)"
[ -x "$CLI" ] || fail "the bundle has no crab client at $CLI"

SUPPORT=$(mktemp -d "${TMPDIR:-/tmp}/crab-install-page.XXXXXX")
APP_PID=""
cleanup() {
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

step "launch a fresh workspace"
CRAB_SUPPORT_DIR="$SUPPORT" "$APP" > "$SUPPORT/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 120); do
    [ -f "$SUPPORT/agent-surface.json" ] && break
    kill -0 "$APP_PID" 2>/dev/null || fail "the app exited during launch; see $SUPPORT/app.log"
    sleep 0.5
done
[ -f "$SUPPORT/agent-surface.json" ] || fail "no agent-surface.json after 60s"
printf '   launched pid %s\n' "$APP_PID"

step "first run is a blank two-profile workspace"
python3 - "$SUPPORT/workspace.json" <<'PY' || fail "the fresh workspace is not the documented shape"
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
if not path.exists():
    raise SystemExit("no workspace.json")
document = json.loads(path.read_text())["document"]
profiles = {p["name"] for p in document["profiles"]}
if not {"Default", "Agent"} <= profiles:
    raise SystemExit(f"profiles are {sorted(profiles)}, expected Default and Agent")
spaces = {s["title"] for w in document["windows"] for s in w["spaces"]}
if not {"Personal", "Agent"} <= spaces:
    raise SystemExit(f"spaces are {sorted(spaces)}, expected Personal and Agent")
if Path(path.parent / "settings.json").exists():
    raise SystemExit("settings.json exists on a first run; the welcome card would not show")
print(f"   profiles {sorted(profiles)}, spaces {sorted(spaces)}, no settings.json")
PY

step "crab doctor: healthy, exit 0"
run doctor > "$SUPPORT/doctor.txt" 2>&1
doctor_status=$?
cat "$SUPPORT/doctor.txt"
[ "$doctor_status" -eq 0 ] || fail "doctor exited $doctor_status, expected 0"
grep -q "the browser is healthy" "$SUPPORT/doctor.txt" || fail "doctor did not report healthy"

step "capabilities name the server and its tools"
run exec capabilities > "$SUPPORT/capabilities.txt" 2>&1 || fail "capabilities failed"
grep -q '"server" : "crab-browser"' "$SUPPORT/capabilities.txt" || fail "server is not crab-browser"
# The exact count lives in one place: `crab doctor` compares the running app's count and digest
# with the CLI's own expectation. A literal here went stale (55 against a 60-tool catalogue) and
# would fail for the wrong reason; this checks the field is present, not what the number is.
grep -q '"tool_count"' "$SUPPORT/capabilities.txt" || fail "capabilities did not report a tool count"

step "open, wait and read one page"
run exec open_tab url=https://example.com > "$SUPPORT/open.txt" 2>&1 || fail "open_tab failed"
TAB=$(run exec list_tabs --json | python3 -c '
import json, sys
outer = json.load(sys.stdin)
tabs = json.loads(outer["data"])["tabs"]
print(next(t["tab_id"] for t in tabs if "example.com" in t.get("url", "")))
') || fail "could not find the opened tab"
printf '   tab %s\n' "$TAB"

run exec wait_for_navigation tab_id="$TAB" > "$SUPPORT/wait.txt" 2>&1 || fail "wait_for_navigation failed"
grep -q '"timed_out" : false' "$SUPPORT/wait.txt" || fail "the wait timed out"
grep -q '"is_loading" : false' "$SUPPORT/wait.txt" || fail "the tab is still loading"

run exec get_page_text tab_id="$TAB" > "$SUPPORT/text.txt" 2>&1 || fail "get_page_text failed"
grep -q "Example Domain" "$SUPPORT/text.txt" || fail "the rendered page text is missing"

step "a second client works alongside, and reclaim frees it"
( sleep 60 | run repl > "$SUPPORT/repl.log" 2>&1 ) &
REPL_PID=$!
attached=1
for _ in $(seq 1 80); do
    run doctor > "$SUPPORT/doctor-held.txt" 2>&1
    status=$?
    # With multiple clients, an attached repl is healthy and named. A transient status file is
    # still a failure to report it, which is why the name is the gate.
    if [ "$status" -eq 0 ] && grep -q "clients:    1/4" "$SUPPORT/doctor-held.txt" \
       && grep -q "crab repl" "$SUPPORT/doctor-held.txt"; then
        attached=0
        break
    fi
    sleep 0.25
done
if [ "$attached" -ne 0 ]; then
    kill "$REPL_PID" 2>/dev/null
    tail -6 "$SUPPORT/doctor-held.txt" >&2 || true
    tail -3 "$SUPPORT/repl.log" >&2 || true
    fail "doctor never reported the attached repl as a client"
fi
printf '   doctor exit 0, client named\n'
run exec capabilities > /dev/null 2>&1 || fail "a second client was not accepted alongside the repl"
printf '   a second exec worked while the repl was attached\n'
run doctor --reclaim --yes > "$SUPPORT/reclaim.txt" 2>&1 || fail "reclaim failed"
grep -q "socket is free" "$SUPPORT/reclaim.txt" || fail "reclaim did not free the socket"
kill "$REPL_PID" 2>/dev/null
run exec capabilities > /dev/null 2>&1 || fail "the next exec did not succeed after reclaim"
printf '   reclaim freed the slot; the next exec succeeded\n'

step "quit"
kill -TERM "$APP_PID"
for _ in $(seq 1 80); do
    kill -0 "$APP_PID" 2>/dev/null || break
    sleep 0.25
done
if kill -0 "$APP_PID" 2>/dev/null; then fail "the app did not quit within 20s"; fi
APP_PID=""
printf '   app quit\n'

printf '\n\033[32mINSTALL PAGE PASSED\033[0m — %s\n' "$BUNDLE"
