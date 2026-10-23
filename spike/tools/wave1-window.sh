#!/usr/bin/env bash
# HANDOVER §8 item 1 — "verify Wave 1 in a running window" — as an instrument that can be re-run.
#
#   1. `get_distilled_dom` returns real structure from a real page   — an agent read; no input, nothing to skew
#   2. ⌘1..⌘N move the model's selected tab to the tab they name     — the model is the oracle, not pixels
#   3. ⌘F opens the find bar                                          — a capture, for a person to look at
#
# Three properties this tool exists to preserve, each one paid for already:
#
#   * A POSITIVE REQUIRES A CHANGE. A chord "matching" the wanted tab proves nothing if that tab was already
#     selected — which is exactly how one run counted ⌘3 as delivered when no key had arrived at all. Every
#     chord is compared against the selection observed immediately *beforehand*, never against the starting one.
#   * SILENCE IS NOT FAILURE. If no chord moves anything while this app was provably frontmost, that is a
#     finding and it says so. If the app could never be brought forward, it says INCONCLUSIVE and names why. A
#     busy machine must be able to produce "inconclusive" and never a false "the feature is broken".
#   * INPUT IS SENT ONLY WHEN FRONTMOST-NESS IS PROVEN, BY UNIX ID. `set frontmost` races a person and loses
#     silently: one run typed ⌘1/⌘2/⌘3/⌘F into a different application entirely, and the region capture that
#     followed photographed *that* application's window. The id is re-read before EVERY key and EVERY capture,
#     and the tool skips loudly instead of sending. Never compare names — two CrabApp instances run side by side.
#
# The browser it drives is a throwaway instance (`CRAB_SUPPORT_DIR`), so it runs alongside the browser somebody
# is using: Chromium's singleton lock is per-directory. It kills exactly the process it started and never
# `pkill -f CrabApp`, which would kill theirs. A trap does the same on any failure, so a broken run leaks nothing.
#
# Usage:
#   spike/tools/wave1-window.sh [--repo DIR] [--support DIR] [--out DIR] [--chords N]
#                               [--keep-support] [--owed]
#
#   --repo      checkout root (default: the one this script lives in)
#   --support   scratch browser directory (default: a fresh temp dir, deleted on exit)
#   --out       where captures go (default: spike/tools/out, gitignored; captures are always kept)
#   --input     the compiled input helper to use (default: <out>/cginput, which macOS must be allowed once)
#   --chords    how many ⌘1..⌘N to try (default 3)
#   --keep-support   do not delete the scratch directory (it holds cookies and cache — throw it away)
#   --owed      print the checks this tool cannot settle alone, with how a person reaches each
#
# Exit status: 0 every automated check green · 1 a check failed · 2 a prerequisite is missing
#              3 inconclusive, or a capture needs a human eye
set -uo pipefail

# ---------------------------------------------------------------- arguments

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SUPPORT=""
OUT=""
INPUT=""
CHORDS=3
KEEP_SUPPORT=0
OWED_ONLY=0

usage() {
  sed -n '/^# Usage:/,/^# Exit status:/p' "${BASH_SOURCE[0]}" | sed 's/^# \?//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)          REPO="$2"; shift 2 ;;
    --support)       SUPPORT="$2"; shift 2 ;;
    --out)           OUT="$2"; shift 2 ;;
    --input)         INPUT="$2"; shift 2 ;;
    --chords)        CHORDS="$2"; shift 2 ;;
    --keep-support)  KEEP_SUPPORT=1; shift ;;
    --owed)          OWED_ONLY=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

TOOLS="$REPO/spike/tools"
APP="$REPO/dist/CrabScape.app/Contents/MacOS/CrabApp"
MCP="$REPO/.build/debug/crab-mcp"
PROBE="$TOOLS/probe.mjs"
OUT="${OUT:-$TOOLS/out}"

rule() { printf '\n\033[1m%s\033[0m\n' "$*"; }

# ---------------------------------------------------------------- the part a person has to do

owed() {
  cat <<'TABLE'
Owed — HANDOVER §8 item 1, the four checks this tool cannot settle for you.

None of these four declares a shortcut (Sources/BaseKit/CommandCatalog.swift), so there is no chord to press:
each is reached through a menu, whose titles are below. They are listed rather than attempted for two reasons,
and the first one is not laziness:

  * NONE OF THEM HAS AN ORACLE AN AGENT CAN READ. Mute is engine-only state — `EngineTab.isMuted` — that is
    never written to the workspace and appears in no tool payload; the other three are pure layout. So the only
    thing that can judge the result is your eyes on the window, and a capture you have to interpret is worth
    less than the keystroke that made it.
  * A MENU CLICK THAT TOGGLES LAYOUT IS WORSE FOR THE NEXT CHECK than a deliberate keystroke: two of the four
    flip state, so an automated sweep would have to undo its own work before the next assertion.

What each looks like when it works, and how to reach it (replace <pid> with the scratch browser's pid — the tool
prints it on launch):

  1. Mute the current tab. Tab menu ▸ "Mute Tab" (cmd.muteTab; also on a sidebar row's context menu).
     Expect the status bar to read "Muted <host>", and audio to stop. Nothing agent-visible changes.
       osascript -e 'tell application "System Events" to tell (first process whose unix id is <pid>) to click menu item "Mute Tab" of menu 1 of menu bar item "Tab" of menu bar 1'

  2. Toggle the toolbar. Sidebar menu ▸ "Show/Hide Toolbar" (cmd.toggleToolbar).
     Expect the omnibox bar to appear/disappear, and the status bar to say "Toolbar shown"/"Toolbar hidden".
       osascript -e 'tell application "System Events" to tell (first process whose unix id is <pid>) to click menu item "Show/Hide Toolbar" of menu 1 of menu bar item "Sidebar" of menu bar 1'

  3. The keyboard-shortcut cheat sheet. The app menu ▸ "Essential Keyboard Shortcuts"
     (cmd.essentialKeyboardShortcuts). Expect a 620×520 overlay headed "Keyboard Shortcuts"; Escape closes it.
       osascript -e 'tell application "System Events" to tell (first process whose unix id is <pid>) to click menu item "Essential Keyboard Shortcuts" of menu 1 of menu bar item "CrabScape" of menu bar 1'

  4. Reveal the sidebar. Sidebar menu ▸ "Show/Hide Sidebar" (cmd.toggleSidebar).
     Expect the 232pt sidebar to appear/disappear, and "Sidebar shown"/"Sidebar hidden" in the status bar.
       osascript -e 'tell application "System Events" to tell (first process whose unix id is <pid>) to click menu item "Show/Hide Sidebar" of menu 1 of menu bar item "Sidebar" of menu bar 1'

The ⌘K palette can invoke any of the four by title, which avoids the menu-bar click — but it needs synthesised
text and is still only as good as the eyes judging the result, so it buys nothing here.

Run spike/tools/wave1-window.sh for the checks that can be automated. HANDOVER.md §8 records what the last run
measured and what stayed inconclusive; a quiet machine is what settles the difference.
TABLE
}

if [ "$OWED_ONLY" -eq 1 ]; then owed; exit 0; fi

# ---------------------------------------------------------------- prerequisites, checked before anything acts

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing prerequisite: $1" >&2; exit 2; }; }
for t in node curl osascript screencapture python3 xcrun; do need "$t"; done
[ -x "$APP" ] || { echo "no app bundle at $APP — run ./scripts/bundle.sh first" >&2; exit 2; }
[ -x "$MCP" ] || { echo "no $MCP — run: swift build --product crab-mcp" >&2; exit 2; }
[ -f "$PROBE" ] || { echo "no $PROBE" >&2; exit 2; }

# ---------------------------------------------------------------- scratch state, and a cleanup that always runs

STATE=""
app_pid=""
fixture_pid=""
SUPPORT_CREATED=0

cleanup() {
  if [ -n "$app_pid" ]; then
    kill -9 "$app_pid" 2>/dev/null && echo "  stopped the scratch browser (pid $app_pid; the one you are using is untouched)"
  fi
  [ -n "$fixture_pid" ] && kill -9 "$fixture_pid" 2>/dev/null
  if [ "$SUPPORT_CREATED" -eq 1 ] && [ "$KEEP_SUPPORT" -eq 0 ] && [ -n "$SUPPORT" ]; then
    rm -rf "$SUPPORT"
  fi
  [ -n "$STATE" ] && rm -rf "$STATE"
  return 0
}
trap cleanup EXIT INT TERM

STATE="$(mktemp -d "${TMPDIR:-/tmp}/wave1-state.XXXXXX")" || exit 2
if [ -z "$SUPPORT" ]; then
  SUPPORT="$(mktemp -d "${TMPDIR:-/tmp}/wave1-support.XXXXXX")" || exit 2
  SUPPORT_CREATED=1
fi
mkdir -p "$SUPPORT" "$OUT"

# A copy of the real workspace, so the scratch browser opens with tabs to move between. It is never written
# back: the scratch instance has its own directory and the real one is not touched. Displaying a space the
# agent surface can see matters, because the chords address what a person can see.
REAL_WORKSPACE="$HOME/Library/Application Support/crab-browser/workspace.json"
if [ -f "$REAL_WORKSPACE" ]; then
  python3 - "$REAL_WORKSPACE" "$SUPPORT/workspace.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
target = None
for window in doc.get("document", {}).get("windows", []):
    for space in window.get("spaces", []):
        if space.get("title") in ("Agent", "Default"):
            target = space.get("id")
    if target:
        window["activeSpaceID"] = target
        break
json.dump(doc, open(sys.argv[2], "w"))
print("  copied the workspace; displaying the space it was copied from" if target is None else "  copied the workspace, displaying a space with tabs")
PY
else
  echo "  no workspace to copy — the scratch browser starts fresh"
fi

# ---------------------------------------------------------------- the fixture, served by this tool

PORTFILE="$STATE/fixture.port"
node "$TOOLS/fixture/serve.mjs" "$PORTFILE" >"$STATE/fixture.log" 2>&1 &
fixture_pid=$!
for _ in $(seq 1 40); do [ -s "$PORTFILE" ] && break; sleep 0.25; done
PORT="$(cat "$PORTFILE" 2>/dev/null || true)"
if [ -z "$PORT" ]; then
  # Print the log rather than pointing at it: the EXIT trap deletes this directory, so a failure message that
  # says "see $STATE/…" is a message that destroys its own evidence before anybody can read it.
  echo "the fixture server never reported a port; its output was:" >&2
  sed 's/^/    /' "$STATE/fixture.log" 2>/dev/null >&2
  exit 2
fi
FIXTURE_URL="http://127.0.0.1:$PORT/"

# ---------------------------------------------------------------- the scratch browser

rule "launching a throwaway browser"
echo "  CRAB_SUPPORT_DIR=$SUPPORT"
CRAB_SUPPORT_DIR="$SUPPORT" nohup "$APP" >"$STATE/app.log" 2>&1 &
app_pid=$!

# Wait on the *file* the app publishes rather than on a probe call: a probe against a browser that is not up yet
# blocks for its own 90-second timeout, which turns a 15-second startup into a very long silence.
ready=0
for _ in $(seq 1 60); do
  kill -0 "$app_pid" 2>/dev/null || {
    echo "  the scratch browser exited during startup; its last lines:" >&2
    tail -8 "$STATE/app.log" 2>/dev/null | sed 's/^/    /' >&2
    exit 2
  }
  [ -s "$SUPPORT/agent-surface.json" ] && { ready=1; break; }
  sleep 1
done
[ "$ready" -eq 1 ] || { echo "  it never published its agent surface within 60s" >&2; exit 2; }
sleep 2   # the socket is listening by now, but let the first paint finish before any capture

mcp() { CRAB_SUPPORT_DIR="$SUPPORT" node "$PROBE" --mcp "$MCP" call "$1" "$2"; }

# One field out of a tool's printed result. The agent surface frames its payload as {"data": ...}, and the
# payload may itself arrive as a JSON string, so unwrap both before walking the path.
field() {
  python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    print(""); raise SystemExit
if isinstance(d, dict) and "data" in d:
    d = d["data"]
if isinstance(d, str):
    try: d = json.loads(d)
    except Exception: print(""); raise SystemExit
for key in sys.argv[1].split("."):
    d = d.get(key) if isinstance(d, dict) else None
print("" if d is None else d)
' "$1"
}

tab_ids() {
  mcp list_tabs '{}' | python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
if isinstance(d, dict) and "data" in d: d = d["data"]
if isinstance(d, str): d = json.loads(d)
for t in d.get("tabs", []): print(t.get("id"))'
}

selected() { mcp get_active_context '{}' | field tab.id; }

# Rects, and the frontmost helpers. `bring_front` is a *request*; `frontmost_is_ours` is the proof, and only
# the proof gates an act.
RECT="$(osascript <<OSA
tell application "System Events"
    set p to first process whose unix id is $app_pid
    set frontmost of p to true
    delay 1
    set position of window 1 of p to {80, 120}
    delay 1
    set pos to position of window 1 of p
    set sz to size of window 1 of p
    return (item 1 of pos as string) & "," & (item 2 of pos as string) & "," & (item 1 of sz as string) & "," & (item 2 of sz as string)
end tell
OSA
)"
X="${RECT%%,*}"; R="${RECT#*,}"; Y="${R%%,*}"; R="${R#*,}"; W="${R%%,*}"; H="${R#*,}"
if [ -z "$H" ]; then
  echo "  could not read its window rect — no window yet, or System Events cannot see the process" >&2
  exit 2
fi
echo "  its window: $X,$Y ${W}x${H}"
WINS="$(osascript -e "tell application \"System Events\" to count windows of (first process whose unix id is $app_pid)" 2>/dev/null)"
echo "  it reports ${WINS:-?} window(s) — more than one makes a single window's rect ambiguous"

bring_front() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $app_pid) to true" >/dev/null 2>&1; }
window_rect() {
  osascript <<OSA
tell application "System Events"
    set p to first process whose unix id is $app_pid
    set pos to position of window 1 of p
    set sz to size of window 1 of p
    return (item 1 of pos as string) & "," & (item 2 of pos as string) & "," & (item 1 of sz as string) & "," & (item 2 of sz as string)
end tell
OSA
}
frontmost_is_ours() {
  local f
  f="$(osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true' 2>/dev/null)"
  [ "$f" = "$app_pid" ]
}

# ---------------------------------------------------------------- the input helper

rule "building the input helper"
# A STABLE path, not the per-run temp directory: macOS grants the permission that lets a binary synthesise
# events *per binary*, so a fresh path each run would ask to be granted on every run. Beside the captures means
# the grant survives.
INPUT="${INPUT:-$OUT/cginput}"
if [ ! -x "$INPUT" ] || [ "$TOOLS/cginput.swift" -nt "$INPUT" ]; then
  xcrun swiftc -O -o "$INPUT" "$TOOLS/cginput.swift" 2>"$STATE/swiftc.err" || {
    echo "  could not build it:" >&2; sed 's/^/    /' "$STATE/swiftc.err" | head -6 >&2; exit 2
  }
fi
echo "  $INPUT"
echo "  Grant it once in System Settings → Privacy & Security → Accessibility, or every key below is dropped"
echo "  silently. Whether it is granted is DISCOVERED BY TRYING, never asked in advance: an earlier version of"
echo "  this tool asked, using a subcommand the helper does not have, read the resulting usage-error exit code"
echo "  as \"not trusted\", and skipped checks that would have worked — a check that lied. The helper already"
echo "  fails closed: when it is not trusted it posts NOTHING and exits 3, so trying is both honest and safe."

verdict_dom=pending
verdict_chords=pending
verdict_find=pending

# ---------------------------------------------------------------- 1. the agent read

rule "1. get_distilled_dom — an agent read of a real page, so nothing can skew it"
mcp open_tab "{\"url\":\"$FIXTURE_URL\"}" >"$STATE/open_tab.txt" 2>&1
sleep 1.5
TAB="$(tab_ids | sed -n '1p')"
for _ in $(seq 1 10); do
  FOUND="$(mcp list_tabs '{}' | python3 -c "
import json, sys
port = '$PORT'
d = json.loads(sys.stdin.read())
if isinstance(d, dict) and 'data' in d: d = d['data']
if isinstance(d, str): d = json.loads(d)
hits = [t for t in d.get('tabs', []) if ':' + port in (t.get('url') or '')]
print(hits[0]['id'] if hits else '')")"
  [ -n "$FOUND" ] && { TAB="$FOUND"; break; }
  sleep 0.5
done
echo "  fixture tab: ${TAB}"

if [ -z "$TAB" ]; then
  echo "  the fixture tab never appeared in list_tabs"
  verdict_dom=failed
else
  mcp get_distilled_dom "{\"tab_id\":\"$TAB\"}" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
    if isinstance(d, dict) and "data" in d: d = d["data"]
    if isinstance(d, str): d = json.loads(d)
except Exception as e:
    print("  could not read the tool result:", e); print("VERDICT: unreadable"); raise SystemExit
def label(x): return x.get("text") if isinstance(x, dict) else x
headings = d.get("headings") or []
links = d.get("links") or []
print("  title    :", d.get("title"))
print("  lang     :", d.get("lang"))
print("  headings :", len(headings), "->", [label(h) for h in headings][:3])
print("  links    :", len(links), "->", [label(l) for l in links][:3])
print("VERDICT:", "green" if headings and links else "failed")
' > "$STATE/dom.txt" || echo "VERDICT: unreadable" > "$STATE/dom.txt"
  sed 's/^VERDICT.*//' "$STATE/dom.txt" | grep . | sed 's/^/  /'
  verdict_dom="$(grep -o 'VERDICT: *[a-z]*' "$STATE/dom.txt" | awk '{print $2}')"
  [ -n "$verdict_dom" ] || verdict_dom=unreadable
  echo "  -> $verdict_dom"
fi

# ---------------------------------------------------------------- 2. the chords, with the model as oracle

rule "2. ⌘1..⌘$CHORDS — does the model's selected tab follow the chord?"
TABS="$(tab_ids)"
N="$(printf '%s\n' "$TABS" | grep -c .)"
if [ "$N" -lt "$CHORDS" ]; then
  echo "  the space the chords address holds $N tab(s); opening more to give ⌘1..⌘$CHORDS targets"
  for _ in $(seq 1 6); do
    [ "$N" -ge "$CHORDS" ] && break
    mcp open_tab "{\"url\":\"$FIXTURE_URL\"}" >/dev/null 2>&1
    sleep 1
    TABS="$(tab_ids)"; N="$(printf '%s\n' "$TABS" | grep -c .)"
  done
fi
echo "  tabs, in the order the chords address them:"
printf '%s\n' "$TABS" | sed 's/^/    /'

if [ "$N" -lt "$CHORDS" ]; then
  echo "  only $N tab(s) exist, so the chords cannot be distinguished"
  verdict_chords=inconclusive
else
  MOVE=0; CHANGE=0; SKIP=0; INPUT_UNTRUSTED=0
  PREV="$(selected)"
  echo "  starting selection: ${PREV}"
  for i in $(seq 1 "$CHORDS"); do
    WANT="$(printf '%s\n' "$TABS" | sed -n "${i}p")"
    bring_front; sleep 0.6
    if ! frontmost_is_ours; then
      echo "  ⌘$i  skipped — not frontmost, so that key would go to somebody else's window"
      SKIP=$((SKIP + 1)); continue
    fi
    "$INPUT" key "$((17 + i))" 1 >/dev/null 2>"$STATE/input.err"     # virtual keys 18/19/20… = 1/2/3…
    rc=$?
    if [ "$rc" -eq 3 ]; then
      echo "  ⌘$i was NOT sent — the helper is not trusted to synthesise events, so nothing is concluded:"
      sed 's/^/    /' "$STATE/input.err"
      INPUT_UNTRUSTED=1
      break
    elif [ "$rc" -ne 0 ]; then
      echo "  ⌘$i  the helper exited $rc without posting; nothing concluded"
      SKIP=$((SKIP + 1)); continue
    fi
    sleep 1.0
    GOT="$(selected)"
    [ "$GOT" != "$PREV" ] && CHANGE=$((CHANGE + 1))
    if [ "$GOT" = "$WANT" ] && [ "$GOT" != "$PREV" ]; then
      echo "  ⌘$i  -> ${GOT%%-*}…  ✔ the selection moved to the tab it names"
      MOVE=$((MOVE + 1))
    elif [ "$GOT" = "$WANT" ]; then
      echo "  ⌘$i  -> ${GOT%%-*}…  (already selected — this proves nothing either way)"
    else
      echo "  ⌘$i  -> ${GOT%%-*}…  (wanted ${WANT%%-*}…)"
    fi
    PREV="$GOT"
  done
  if [ "$INPUT_UNTRUSTED" -eq 1 ]; then
    verdict_chords=inconclusive
  elif [ "$CHANGE" -eq 0 ] && [ "$SKIP" -gt 0 ]; then
    echo "  INCONCLUSIVE — $SKIP of $CHORDS could not even be sent: this app was never frontmost."
    verdict_chords=inconclusive
  elif [ "$CHANGE" -eq 0 ]; then
    echo "  ✗ nothing moved, and every chord was sent while this app WAS frontmost. That is a finding."
    verdict_chords=failed
  elif [ "$MOVE" -eq "$CHANGE" ]; then
    echo "  ✔ every chord that moved, moved to the tab it names ($MOVE of $CHANGE)."
    verdict_chords=green
  else
    echo "  keys arrive — $CHANGE moved — but $((CHANGE - MOVE)) moved somewhere other than the named tab."
    echo "  Worth reporting: either the ordering differs from list_tabs, or the chord means something else."
    verdict_chords=partial
  fi
fi

# ---------------------------------------------------------------- 3. the capture

rule "3. ⌘F — does the find bar appear? (the bar renders top-trailing over the panes)"
SHOT="$OUT/findbar.png"
verdict_find=inconclusive
bring_front; sleep 0.5
if ! frontmost_is_ours; then
  echo "  skipped — not frontmost, and a region capture would photograph somebody else's window"
else
  "$INPUT" key 3 1 >/dev/null 2>"$STATE/input.err"      # virtual key 3 = F
  rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "  ⌘F was NOT sent — the helper is not trusted to synthesise events:"
    sed 's/^/    /' "$STATE/input.err"
  elif [ "$rc" -ne 0 ]; then
    echo "  the helper exited $rc, so ⌘F was not reliably sent"
  else
    sleep 1.2
    bring_front; sleep 0.4
    if frontmost_is_ours; then
      # Prove the rectangle at the moment of the act, exactly as frontmost-ness is proven: `screencapture -R`
      # takes a rectangle of the SCREEN, not of a window, so a window that moved since launch means the capture
      # frames the wrong thing — and anything overlapping the rectangle lands in the image too.
      NOW="$(window_rect)"
      if [ -n "$NOW" ] && [ "$NOW" != "$X,$Y,$W,$H" ]; then
        echo "  its window is now $NOW, not $X,$Y,$W,$H as at launch — capturing the current rect"
        X="${NOW%%,*}"; R="${NOW#*,}"; Y="${R%%,*}"; R="${R#*,}"; W="${R%%,*}"; H="${R#*,}"
      fi
      screencapture -x -R "$X,$Y,$W,$H" "$SHOT"
      echo "  wrote $SHOT"
      echo "  A find field at the top-right means pass. Two caveats before you read anything into it: this is a"
      echo "  rectangle of the SCREEN rather than of a window, so anything overlapping it is in the image; and it"
      echo "  is a copy of a workspace, so it can carry tab titles and whatever was in the omnibox."
      verdict_find=look
    else
      echo "  skipped the capture — not frontmost"
    fi
  fi
fi

# ---------------------------------------------------------------- verdicts

rule "verdicts"
printf '  1 distilled dom  : %s\n' "$verdict_dom"
printf '  2 chords ⌘1..⌘%s  : %s\n' "$CHORDS" "$verdict_chords"
printf '  3 ⌘F find bar    : %s\n' "$verdict_find"
echo
echo "  0 all green · 1 failed · 2 prerequisite · 3 inconclusive, or a capture needing your eyes"
echo "  green and failed are measurements; inconclusive means this machine could not answer, and it is not a bug."

rc=0
for v in "$verdict_dom" "$verdict_chords" "$verdict_find"; do
  case "$v" in
    failed|unreadable) rc=1 ;;
    green) ;;
    *) [ "$rc" -eq 0 ] && rc=3 ;;
  esac
done
exit "$rc"
