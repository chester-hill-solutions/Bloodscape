#!/usr/bin/env bash
#
# FN13-3's acceptance check (FIELD-NOTES-13 §3): a value that cannot live on a command line —
# multi-line, or long enough that a terminal's ~4 kB line discipline would cut it silently — comes
# from a file via `value=@file:<path>`.
#
#   ./scripts/file-value-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-W1.app ./scripts/file-value-smoke.sh
#
# It drives the real `.build/debug/crab` against a scratch app and a loopback fixture page with a
# textarea, because the unit tests cover `FileValue` and the tokenizer in isolation while only a
# subprocess run covers the wiring: tokenize → parsePairs → resolve → the single client slot.
#
# Three facts are pinned, each one a failure the field note recorded:
#   1. A multi-line file's bytes arrive whole, byte-for-byte, minus the one trailing line ending.
#   2. A quoted backslash is no longer eaten: `value="a\nb"` through the repl means backslash-n,
#      not `anb` (the old rule) and not a newline (a line cannot carry one).
#   3. A broken reference is refused, by name, before the call takes a client slot — never a
#      silent empty value.
#
# The app defaults to dist/CrabScape.app; the CLI is always the working tree's build. It never
# touches the real support directory, never uses CDP, and never uses file:// (DEC-15).
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"
CLI=".build/debug/crab"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"
[ -x "$CLI" ] || fail "no CLI at $CLI (run swift build --product crab first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-file-value.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-file-value-fixture.XXXXXX") || fail "could not make a fixture directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH" "$FIXTURE"
}
trap cleanup EXIT

step "fixtures"
cat >"$FIXTURE/value.html" <<'HTML'
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>Value fixture — hidden model</title></head>
<body>
  <h1>Value fixture</h1>
  <!-- Hidden, so the value is delivered to the page and readable back, but a person never sees it:
       the shape FIELD-NOTES-13 §3 pushed a 12 kB VAN editor model through. -->
  <textarea id="model" name="messageContent.DragAndDropJson" style="display:none">initial</textarea>
</body>
</html>
HTML

# The value: multi-line, with quotes and a literal backslash-n sequence, ending in the newline an
# editor writes as file structure. This is exactly what a command line cannot carry.
cat >"$SCRATCH/model.json" <<'VALUE'
line one
line two with "quotes" and a backslash \ here
and a literal \n that stays two characters
VALUE

PORT=$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
) || fail "could not choose a loopback port"

step "launch"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!
export CRAB_SUPPORT_DIR="$SCRATCH"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 120); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    kill -0 "$APP_PID" 2>/dev/null || fail "the app exited during launch; see $SCRATCH/app.log"
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

step "the CLI delivers a file value whole"
CLI="$CLI" VALUE_FILE="$SCRATCH/model.json" PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the file-value probe failed"
import json, os, subprocess, sys, time

support = sys.argv[1]
cli = os.environ["CLI"]
port = os.environ["PORT"]
value_file = os.environ["VALUE_FILE"]

def run(*arguments, stdin=None):
    return subprocess.run(
        [cli, *arguments], capture_output=True, text=True, input=stdin,
        env={**os.environ, "CRAB_SUPPORT_DIR": support},
    )

def call(tool, **arguments):
    pairs = [f"{key}={value}" for key, value in arguments.items()]
    result = run("exec", tool, *pairs, "--json")
    assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
    envelope = json.loads(result.stdout)
    return json.loads(envelope["data"])

# --- Open the fixture and find its tab -------------------------------------------
opened = run("exec", "open_tab", f"url=http://127.0.0.1:{port}/value.html", "--json")
assert opened.returncode == 0, (opened.returncode, opened.stdout, opened.stderr)
tabs = call("list_tabs")["tabs"]
tab = next(t["tab_id"] for t in tabs if f":{port}/" in t.get("url", ""))
print(f"   open_tab -> {tab}")
assert call("wait_for_navigation", tab_id=tab)["timed_out"] is False

before = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert before["value"] == "initial", before
print("   get_field -> initial value, as the fixture authored it")

# --- 1. The multi-line file, byte for byte ----------------------------------------
raw = open(value_file, encoding="utf-8").read()
expected = raw[:-1] if raw.endswith("\n") else raw  # one trailing line ending is structure
assert expected.count("\n") == 2, expected

write = call("set_field", tab_id=tab, selector="textarea#model", value=f"@file:{value_file}")
assert write["verified"] is True, write
assert write["value_length"] == len(expected.encode("utf-8")), write
print(f"   set_field value=@file:… -> verified, {write['value_length']} bytes")

readback = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert not readback["is_truncated"], readback
assert readback["value"] == expected, (readback["value"], expected)
print("   get_field -> the file's bytes came back identical, newlines and all")

# --- 2. A quoted backslash is literal, through the repl's own tokenizer ------------
# The exec path gets argv already split by the shell; the repl line is where the tokenizer lives,
# and it is where FIELD-NOTES-13 §3 saw `a\nb` arrive as `anb`. Pipe the line in (a writer exists,
# so the repl accepts it), then read the value back with a one-shot call.
repl_line = f'set_field tab_id={tab} selector=textarea#model value="a\\nb"\nquit\n'
repl = run("repl", "--idle-timeout", "10", stdin=repl_line)
assert repl.returncode == 0, (repl.returncode, repl.stdout, repl.stderr)
literal = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=100)
assert literal["value"] == "a\\nb", literal
print('   repl value="a\\nb" -> get_field reads back exactly a backslash and an n')

# --- 3. A broken reference is refused by name, with no half a value ----------------
missing = os.path.join(support, "not-there.json")
refused = run("exec", "set_field", f"tab_id={tab}", "selector=textarea#model",
              f"value=@file:{missing}", "--json")
assert refused.returncode == 1, (refused.returncode, refused.stdout, refused.stderr)
assert refused.stdout == "", refused.stdout
assert "names a file that is not there" in refused.stderr, refused.stderr
assert missing in refused.stderr, refused.stderr
print("   broken @file: -> exit 1, the argument and path named, nothing printed to stdout")

kept = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=100)
assert kept["value"] == "a\\nb", kept
print("   the refused write changed nothing — the field kept its previous value")
PY

printf '\n\033[32mPASS\033[0m — a file value arrives whole; a backslash is not eaten; a broken reference refuses before the call\n'
