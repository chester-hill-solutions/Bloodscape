#!/usr/bin/env bash
#
# The WS-G S11 acceptance check: a 3x-viewport page returns a taller full-page image, the default
# capture is still the viewport, a 30 000 px page is clamped to 16 000 and marked truncated, and the
# device-metrics override is cleared afterwards (the page's own `innerHeight` returns).
#
#   ./scripts/fullpage-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-FullPage.app ./scripts/fullpage-smoke.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-fullpage.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-fullpage-fixture.XXXXXX") || fail "could not make a fixture directory"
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

cat >"$FIXTURE/index.html" <<'HTML'
<!doctype html><html><head><meta charset="utf-8"><title>Full page fixture</title>
<style>html,body{margin:0;padding:0} #tall{width:100%;background:linear-gradient(180deg,#1d4ed8,#f59e0b)}</style>
</head><body>
<div id="tall"></div>
<input id="vh" value="">
<script>
  const h = Number(new URLSearchParams(location.search).get('h') || '2100');
  document.getElementById('tall').style.height = h + 'px';
  const vh = document.getElementById('vh');
  const update = () => { vh.value = String(window.innerHeight); };
  update();
  window.addEventListener('resize', update);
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

step "full page"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the full-page probe failed"
import base64, json, os, socket, struct, sys, time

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

def png_size(payload):
    data = base64.b64decode(payload["image_base64"])
    assert data[:8] == b"\x89PNG\r\n\x1a\n", data[:8]
    return struct.unpack(">II", data[16:24])

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "fullpage-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

def check(height, expect_truncated):
    opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/?h={height}")
    tab = opened["tab_id"]
    time.sleep(3.0)
    before = call("get_field", tab_id=tab, selector="#vh", max_bytes=100)["value"]
    viewport = call("screenshot", tab_id=tab, max_pixel_size=4000)
    vw, vh = png_size(viewport)
    full = call("screenshot", tab_id=tab, max_pixel_size=4000, full_page="true")
    if "image_base64" not in full:
        raise SystemExit(f"full-page capture failed: {full}")
    fw, fh = png_size(full)
    after = call("get_field", tab_id=tab, selector="#vh", max_bytes=100)["value"]
    assert after == before, (before, after)
    assert full["is_truncated"] is expect_truncated, full
    if expect_truncated:
        assert full["captured_height"] == 16000, full
    else:
        assert fh > vh, (fh, vh)
        assert full["captured_height"] == full["page_height"], full
    print(f"   {height}px page: viewport {vw}x{vh}, full {fw}x{fh}, "
          f"page_height={full['page_height']}, captured_height={full['captured_height']}, "
          f"truncated={full['is_truncated']}, innerHeight restored={after}")

check(2100, False)
check(30000, True)

f.close(); sock.close()
PY

printf '\n\033[32mPASS\033[0m — full page is taller, clamped honestly, and the override is restored\n'
