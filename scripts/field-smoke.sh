#!/usr/bin/env bash
#
# The WS-G S6/S7 acceptance check: a hidden 15 KB model, a password refusal, a byte-identical
# round-trip, listeners firing once per event, an honest `verified: false`, and an audit record with
# the selector and a digest but never the value.
#
#   ./scripts/field-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Doctor.app ./scripts/field-smoke.sh
#
# It launches a scratch app and a loopback fixture server. It never touches the real support
# directory and never uses CDP.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-field.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-field-fixture.XXXXXX") || fail "could not make a fixture directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH" "$FIXTURE"
}
trap cleanup EXIT

cat >"$FIXTURE/index.html" <<'HTML'
<!doctype html>
<html>
<head><meta charset="utf-8"><title>Field fixture</title></head>
<body>
  <textarea id="model" name="messageContent.DragAndDropJson" style="display:none"></textarea>
  <input id="pw" type="password" value="secret">
  <input id="agree" type="checkbox">
  <input id="counts" value="0/0">
  <input id="rewrite" value="old">
  <script>
    const model = document.getElementById('model');
    const counts = document.getElementById('counts');
    model.value = JSON.stringify({ template: 'x'.repeat(15000), n: 15000 });
    let inputCount = 0, changeCount = 0;
    model.addEventListener('input', () => { inputCount++; counts.value = inputCount + '/' + changeCount; });
    model.addEventListener('change', () => { changeCount++; counts.value = inputCount + '/' + changeCount; });
    const rewrite = document.getElementById('rewrite');
    rewrite.addEventListener('input', () => { rewrite.value = 'rewritten'; });
  </script>
</body>
</html>
HTML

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
for _ in $(seq 1 80); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

step "field verbs"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the field probe failed"
import json, os, socket, sys, time

support = sys.argv[1]
discovery = json.load(open(os.path.join(support, "agent-surface.json")))
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(discovery["mcpSocketPath"])
f = sock.makefile("rwb", buffering=0)
next_id = 0

def request(method, params=None):
    global next_id
    next_id += 1
    message = {"jsonrpc": "2.0", "id": next_id, "method": method}
    if params is not None:
        message["params"] = params
    f.write((json.dumps(message) + "\n").encode())
    while True:
        line = f.readline()
        if not line:
            raise SystemExit("socket closed")
        obj = json.loads(line)
        if obj.get("id") != next_id:
            continue
        if "error" in obj:
            raise SystemExit(f"error: {obj['error']}")
        return obj["result"]

def call(name, **arguments):
    result = request("tools/call", {
        "name": name,
        "arguments": {k: str(v) for k, v in arguments.items()},
    })
    text = result["content"][0]["text"]
    if result.get("isError"):
        return {"__error__": text}
    envelope = json.loads(text)
    return json.loads(envelope["data"]) if "data" in envelope else envelope

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "field-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/index.html")
tab = opened["tab_id"]
time.sleep(2.0)

field = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert field["value_length"] > 15000, field
assert field["is_truncated"] is False, field
original = field["value"]
print(f"   read {field['value_length']} bytes, not truncated")

password = call("get_field", tab_id=tab, selector="#pw")
assert "__error__" in password and "password" in password["__error__"], password
print("   password field refused")

write = call("set_field", tab_id=tab, selector="textarea#model", value=original)
assert write["verified"] is True, write
assert write["events"] == ["input", "change"], write
print("   write verified with input+change")

readback = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert readback["value"] == original, "round-trip is not byte-identical"
print("   round-trip is byte-identical")

counts = call("get_field", tab_id=tab, selector="#counts")
assert counts.get("value") == "1/1", counts
print("   listeners fired once per event type")

rewrite = call("set_field", tab_id=tab, selector="#rewrite", value="new")
assert rewrite["verified"] is False, rewrite
print("   a page that rewrites the field yields verified false")

checkbox = call("set_field", tab_id=tab, selector="#agree", value="true")
assert checkbox["verified"] is True, checkbox
checked = call("get_field", tab_id=tab, selector="#agree")
assert checked.get("checked") is True, checked
print("   checkbox write and read agree")

f.close()
sock.close()
PY

step "audit"
AUDIT="$SCRATCH/audit.jsonl"
grep -q '"targetSelector":"textarea#model"' "$AUDIT" || fail "the audit has no targetSelector"
grep -q '"valueDigest":"' "$AUDIT" || fail "the audit has no valueDigest"
if grep -q 'template' "$AUDIT"; then
    fail "the audit contains the written value"
fi
printf '   selector and SHA-256 present; value absent\n'

printf '\n\033[32mPASS\033[0m — hidden field read/write, refusal, events, verified and audit all behaved\n'
