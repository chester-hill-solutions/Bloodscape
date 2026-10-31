#!/usr/bin/env bash
#
# The WS-G S8–S10 acceptance check: frame enumeration, same-origin and cross-origin reads, a
# frame-scoped field write, and a click on a button inside a cross-origin iframe.
#
#   ./scripts/frame-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Frames.app ./scripts/frame-smoke.sh
#
# It launches a scratch app and a loopback fixture server. It never uses CDP.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-frames.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-frames-fixture.XXXXXX") || fail "could not make a fixture directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH" "$FIXTURE"
}
trap cleanup EXIT

PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
) || fail "could not choose a loopback port"

cat >"$FIXTURE/index.html" <<HTML
<!doctype html><html><body>
<h1>Top document</h1>
<iframe id="same" name="same" src="/child.html?which=same"></iframe>
<iframe id="cross" name="cross" src="http://localhost:$PORT/child.html?which=cross"></iframe>
</body></html>
HTML

cat >"$FIXTURE/child.html" <<'HTML'
<!doctype html><html><body>
<h2>Child document</h2>
<p id="who"></p>
<input id="frameField" value="frame value">
<button id="frameButton">Press</button>
<p id="clicked"></p>
<script>
  document.getElementById('who').textContent = new URLSearchParams(location.search).get('which') || 'unknown';
  document.getElementById('frameButton').addEventListener('click', () => {
    document.getElementById('clicked').textContent = 'frame button clicked';
  });
</script>
</body></html>
HTML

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

step "frames"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the frame probe failed"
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
    "clientInfo": {"name": "frame-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/index.html")
tab = opened["tab_id"]
time.sleep(3.0)

frames = call("list_frames", tab_id=tab, max_frames=32)["frames"]
print(f"   {len(frames)} frames: " + ", ".join(frame["name"] or "main" for frame in frames))
assert len(frames) == 3, frames
main = [frame for frame in frames if frame["is_main"]][0]
same = [frame for frame in frames if frame["name"] == "same"][0]
cross = [frame for frame in frames if frame["name"] == "cross"][0]
assert same["is_same_origin_as_top"] is True, same
assert cross["is_same_origin_as_top"] is False, cross
assert cross["parent_frame_id"] == main["id"], cross
print("   parentage and origin relation correct")

for frame, expected in ((same, "same"), (cross, "cross")):
    text = call("get_page_text", tab_id=tab, frame_id=frame["id"], limit=500)
    assert expected in text.get("text", ""), text
print("   same-origin and cross-origin text reads differ from the top")

field = call("get_field", tab_id=tab, frame_id=cross["id"], selector="#frameField", max_bytes=1000)
assert field.get("value") == "frame value", field
write = call("set_field", tab_id=tab, frame_id=cross["id"], selector="#frameField", value="changed")
assert write.get("verified") is True, write
assert write.get("verification_scope") == "element_value", write
readback = call("get_field", tab_id=tab, frame_id=cross["id"], selector="#frameField", max_bytes=1000)
assert readback.get("value") == "changed", readback
print("   cross-origin field read/write round-trips")

handles = call("get_element_handles", tab_id=tab, frame_id=cross["id"], max_handles=50)
button = [element for element in handles["elements"] if element["role"] == "button"][0]
click = call("click", tab_id=tab, handle=button["handle"])
assert click.get("handle") == button["handle"], click
after = call("get_page_text", tab_id=tab, frame_id=cross["id"], limit=1000)
assert "frame button clicked" in after.get("text", ""), after
print("   cross-origin handle click landed in the child document")

f.close(); sock.close()
PY

printf '\n\033[32mPASS\033[0m — frames, cross-origin reads, field write and handle click all behaved\n'
