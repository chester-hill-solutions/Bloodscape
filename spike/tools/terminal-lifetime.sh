#!/usr/bin/env bash
# T3 (TERMINAL-PANEL.md): does the shell — and the job it is running — die with the app?
#
# The policy (doc §3) has three layers, so this measures all three, each in its own throwaway instance
# because a positive requires a change:
#
#   1. dock closed   — ⌃` again: dismantle → terminate() (master close + SIGTERM to the shell)
#   2. window closed — the scene torn down: the same path
#   3. app killed    — `kill -9`: no code of ours runs; the kernel must hang the terminal up
#
# The hard case is deliberately **a foreground job** (`sleep 1000`), not an idle prompt: an idle `zsh`
# dies from almost anything, while a running job is what actually gets orphaned. A path that leaves the
# `sleep` behind FAILS even if the shell is gone.
#
# Rules, the same as terminal-live.sh and for the same reasons:
#   * input only when frontmost-ness is proven, by unix id;
#   * a throwaway instance (`CRAB_SUPPORT_DIR`), short so the agent socket stays private;
#   * exactly the process it started is killed.
#
# Exit: 0 every path passed · 1 a path failed · 2 a prerequisite is missing · 3 inconclusive
# (locked screen, or a step that could not be driven — reported, never silently called a pass).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="${CRAB_LIVE_APP:-$REPO/dist/CrabScape.app/Contents/MacOS/CrabApp}"
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

[ -x "$APP" ] || { echo "no app bundle at $APP — run ./scripts/bundle.sh first" >&2; exit 2; }
for t in osascript pgrep ps; do
  command -v "$t" >/dev/null 2>&1 || { echo "missing prerequisite: $t" >&2; exit 2; }
done

# A locked screen voids the whole measurement (keys go to the lock screen). Same guard as the live check.
if ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
  echo "INCONCLUSIVE — the screen is locked; no key can reach the app. Unlock and re-run." >&2
  exit 3
fi

pass=0 fail=0 inconclusive=0

# MARK: - per-instance helpers

frontmost_is_ours() {
  [ "$(osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true' 2>/dev/null)" = "$app_pid" ]
}
bring_front() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $app_pid) to true" >/dev/null 2>&1; }

# Direct children of the app whose command is a shell. CEF also spawns helpers, so filter by name.
shell_pid() {
  local child comm
  for child in $(pgrep -P "$app_pid" 2>/dev/null); do
    comm=$(ps -o comm= -p "$child" 2>/dev/null) || continue
    case "$comm" in *zsh*) echo "$child"; return 0 ;; esac
  done
  return 1
}
# The foreground job the shell is running (what an idle-prompt test would miss).
job_pid() {
  local shell="$1" child comm
  for child in $(pgrep -P "$shell" 2>/dev/null); do
    comm=$(ps -o comm= -p "$child" 2>/dev/null) || continue
    case "$comm" in *sleep*) echo "$child"; return 0 ;; esac
  done
  return 1
}
wait_until() { # <tenths> <predicate...>
  local ticks=$1; shift
  local i
  for ((i = 0; i < ticks; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done
  return 1
}
wait_gone() { # <pid> <tenths>
  local pid=$1 ticks=$2 i
  for ((i = 0; i < ticks; i++)); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  return 1
}

cleanup() {
  [ -n "${app_pid:-}" ] && kill -9 "$app_pid" 2>/dev/null
  [ -n "${SUPPORT:-}" ] && rm -rf "$SUPPORT"
  return 0
}
# An interrupted run must not leave a throwaway browser (and its shell) behind — the very thing this
# script exists to prove does not happen.
trap cleanup EXIT INT TERM

# MARK: - one exit path

# measure <name> <act-command...>
measure() {
  local name=$1; shift
  local state_dir support shell job
  state_dir="$(mktemp -d "${TMPDIR:-/tmp}/term-life-state.XXXXXX")"
  support="$(mktemp -d "${CRAB_LIVE_SUPPORT_BASE:-/private/tmp}/t3-life.XXXXXX")"
  SUPPORT="$support"; app_pid=""

  CRAB_SUPPORT_DIR="$support" nohup "$APP" >"$state_dir/app.log" 2>&1 &
  app_pid=$!

  if ! wait_until 600 test -s "$support/agent-surface.json"; then
    echo "  $name: INCONCLUSIVE — the throwaway app never published its discovery file"
    tail -4 "$state_dir/app.log" 2>/dev/null | sed 's/^/      /'
    inconclusive=$((inconclusive + 1))
    cleanup; rm -rf "$state_dir"; app_pid=""; return
  fi
  sleep 1
  bring_front; sleep 1
  if ! frontmost_is_ours; then
    echo "  $name: INCONCLUSIVE — could not bring the throwaway app to the front"
    inconclusive=$((inconclusive + 1))
    cleanup; rm -rf "$state_dir"; app_pid=""; return
  fi

  # Open the dock, then prove a shell appeared.
  osascript -e 'tell application "System Events" to key code 50 using {control down}' >/dev/null 2>&1
  if ! wait_until 100 shell_pid; then
    echo "  $name: INCONCLUSIVE — ⌃\` did not produce a shell (did the dock open?)"
    inconclusive=$((inconclusive + 1))
    cleanup; rm -rf "$state_dir"; app_pid=""; return
  fi
  shell=$(shell_pid)

  # Run a foreground job, so "no orphan" means "no orphaned *work*", not just "no idle shell".
  bring_front
  osascript -e 'tell application "System Events" to keystroke "sleep 1000"' >/dev/null 2>&1
  osascript -e 'tell application "System Events" to key code 36' >/dev/null 2>&1
  if ! wait_until 100 job_pid "$shell"; then
    echo "  $name: INCONCLUSIVE — the typed command did not reach the shell (no sleep child)"
    inconclusive=$((inconclusive + 1))
    cleanup; rm -rf "$state_dir"; app_pid=""; return
  fi
  job=$(job_pid "$shell")
  echo "  $name: shell=$shell job=$job — acting"

  if ! "$@" >/dev/null 2>&1; then
    echo "  $name: INCONCLUSIVE — the act could not be driven; that is not a pass"
    inconclusive=$((inconclusive + 1))
    cleanup; rm -rf "$state_dir"; app_pid=""; return
  fi

  local shell_gone=0 job_gone=0
  wait_gone "$shell" 100 && shell_gone=1
  wait_gone "$job" 100 && job_gone=1

  if [ "$shell_gone" -eq 1 ] && [ "$job_gone" -eq 1 ]; then
    echo "  $name: PASS — shell and foreground job both gone"
    pass=$((pass + 1))
  else
    echo "  $name: FAIL — shell_gone=$shell_gone job_gone=$job_gone (survivors: $(pgrep -P "$shell" 2>/dev/null | tr '\n' ' '))"
    fail=$((fail + 1))
  fi

  cleanup; rm -rf "$state_dir"; app_pid=""
}

# MARK: - the three paths

echo "measuring the three exit paths against $APP"

act_dock() { osascript -e 'tell application "System Events" to key code 50 using {control down}' >/dev/null 2>&1; }
act_window() {
  # The app rebinds ⌘W to Close Tab, so the window is closed through its own close button.
  osascript -e "tell application \"System Events\" to click button 1 of window 1 of (first process whose unix id is $app_pid)" >/dev/null 2>&1 || return 1
  sleep 0.5
  # If the window is still on screen the click did not take. That is "not driven", never a pass — and
  # the window server is the oracle here, not System Events (which reports 0 windows for this app).
  [ -z "$(swift "$REPO/spike/tools/window-id.swift" "$app_pid" 2>/dev/null)" ]
}
act_kill() { kill -9 "$app_pid" 2>/dev/null; }

measure "1. dock closed (⌃\`)" act_dock
measure "2. window closed (close button)" act_window
measure "3. app killed (kill -9)" act_kill

echo
echo "passed: $pass · failed: $fail · inconclusive: $inconclusive"
if [ "$fail" -gt 0 ]; then echo "FAIL — a shell or its job survived an exit path" >&2; exit 1; fi
if [ "$inconclusive" -gt 0 ]; then echo "INCONCLUSIVE — some paths could not be driven; see above" >&2; exit 3; fi
echo "PASS — every measured exit path took the shell and its foreground job with it"
