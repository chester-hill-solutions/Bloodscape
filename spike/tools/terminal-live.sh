#!/usr/bin/env bash
# T1 live check (TERMINAL-PANEL.md): in a real CrabScape window, does ⌃` open the terminal dock on a
# live shell? Drives a throwaway instance and captures it, because the wiring — command → flag → dock →
# PTY — is exactly the part unit tests cannot reach.
#
# The three rules are wave1-window.sh's, for the reasons its header gives, and none is decoration:
#   * INPUT IS SENT ONLY WHEN FRONTMOST-NESS IS PROVEN, BY UNIX ID — `set frontmost` races a person and
#     loses silently, and the capture that follows would photograph somebody else's window.
#   * THE INSTANCE IS A THROWAWAY (`CRAB_SUPPORT_DIR`), so it runs beside the browser in use.
#   * EXACTLY THE PROCESS IT STARTED IS KILLED. Never `pkill -f CrabApp`.
#
# Exit: 0 the dock opened and rendered · 2 a prerequisite is missing · 3 inconclusive (frontmost denied,
# or the capture is unreadable and needs eyes).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$REPO/spike/tools/out"
# Overridable so the check can run against a throwaway bundle (`cef bundle --output <scratch>`)
# without replacing the bundle a person's browser is running from.
APP="${CRAB_LIVE_APP:-$REPO/dist/CrabScape.app/Contents/MacOS/CrabApp}"

[ -x "$APP" ] || { echo "no app bundle at $APP — run ./scripts/bundle.sh first" >&2; exit 2; }
for t in osascript screencapture; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing prerequisite: $t" >&2; exit 2; }
done

# A locked screen voids every premise below: the front belongs to `loginwindow`, synthesized keys go
# to the lock screen, and a capture photographs it. Say that, rather than a confusing "could not bring
# it to the front" that reads like a failure of the app under test. (Measured the hard way, 2026-10-24.)
if ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
  echo "INCONCLUSIVE — the screen is locked; keys would go to the lock screen. Unlock and re-run." >&2
  exit 3
fi

STATE="$(mktemp -d "${TMPDIR:-/tmp}/term-live.XXXXXX")"
# The support dir must stay SHORT. The agent socket lives at `<support>/agent.sock`, and when that
# path exceeds 100 bytes the host falls back to a **shared** `$TMPDIR/crab-<uid>.sock`
# (AgentSurfaceHost.chooseSocketPath) — which would collide with the browser already running, and the
# capture would then be of the wrong window. `/private/tmp` is short and per-user, so the socket and
# the discovery file stay private to this instance.
SUPPORT="$(mktemp -d "${CRAB_LIVE_SUPPORT_BASE:-/private/tmp}/t1-live.XXXXXX")"
app_pid=""
cleanup() {
  [ -n "$app_pid" ] && kill -9 "$app_pid" 2>/dev/null && echo "  stopped the scratch browser (pid $app_pid)"
  rm -rf "$STATE" "$SUPPORT"
  return 0
}
trap cleanup EXIT INT TERM
mkdir -p "$OUT"

echo "launching a throwaway CrabScape (CRAB_SUPPORT_DIR=$SUPPORT)"
CRAB_SUPPORT_DIR="$SUPPORT" nohup "$APP" >"$STATE/app.log" 2>&1 &
app_pid=$!
for _ in $(seq 1 60); do
  kill -0 "$app_pid" 2>/dev/null || { echo "  it exited during startup; last lines:"; tail -8 "$STATE/app.log" | sed 's/^/    /' >&2; exit 2; }
  [ -s "$SUPPORT/agent-surface.json" ] && break
  sleep 1
done
sleep 2

frontmost_is_ours() {
  [ "$(osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true' 2>/dev/null)" = "$app_pid" ]
}
bring_front() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $app_pid) to true" >/dev/null 2>&1; }
# The window number, not a rect. `screencapture -l` captures the window itself (unoccluded, and no
# arithmetic on a rect that may have moved), and the number comes from the window server rather than
# System Events — which reported **zero** windows for this CEF app while the window server plainly had
# one (measured 2026-10-24). See `window-id.swift`.
window_number() { swift "$REPO/spike/tools/window-id.swift" "$app_pid" 2>/dev/null; }

bring_front; sleep 1
if ! frontmost_is_ours; then
  echo "INCONCLUSIVE — could not bring the scratch browser to the front; no key was sent" >&2
  exit 3
fi

echo "1. ⌃\` should open the dock"
osascript -e 'tell application "System Events" to key code 50 using {control down}' >/dev/null 2>&1
sleep 2

bring_front; sleep 0.5
if ! frontmost_is_ours; then
  echo "INCONCLUSIVE — lost frontmost before the capture" >&2
  exit 3
fi
WINDOW="$(window_number)"
if [ -z "$WINDOW" ]; then echo "  could not find the scratch browser's window" >&2; exit 3; fi

SHOT="$OUT/terminal-open.png"
screencapture -x -l "$WINDOW" "$SHOT"
echo "  wrote $SHOT"
echo "  A terminal panel under the panes, showing a shell prompt, means pass."

echo
echo "Read the capture with your own eyes — this tool proves the chord reached the app, not what it drew."
exit 3
