#!/usr/bin/env bash
#
# The native-surface acceptance check: every browser interaction surface the agent cannot answer
# must be *visible* and *cancellable*, and page work must say which surface is blocking it rather
# than timing out.
#
#   CRAB_BUNDLE=dist/CrabScape.app ./scripts/native-surfaces-smoke.sh
#
# It launches the app against a throwaway support directory, serves a loopback fixture, and drives
# the agent surface over the real socket. It never touches the real support directory and never
# answers a person-owned surface for the person.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-surfaces.XXXXXX") || fail "could not make a scratch directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    [ "${KEEP:-0}" = "1" ] || rm -rf "$SCRATCH"
}
trap cleanup EXIT

PORT=$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
) || fail "could not choose a loopback port"

cat >"$SCRATCH/server.py" <<'PY'
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1])

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/index.html":
            body = b'''<!doctype html><html><head><meta charset="utf-8"><title>Surface fixture</title></head><body>
<button id="open-picker">Pick a file</button>
<input id="file" type="file">
<a id="auth" href="/auth">Sign in</a>
<button id="open-auth-image">Auth image</button>
<p id="body">surface fixture ready</p>
<img id="protected" alt="">
<script>
document.getElementById('open-picker').addEventListener('click', function () {
  document.getElementById('file').click();
});
document.getElementById('open-auth-image').addEventListener('click', function () {
  document.getElementById('protected').src = '/auth';
});
</script>
</body></html>'''
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/auth":
            body = b"authentication required"
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="CrabSmoke"')
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)

    def log_message(self, *args):
        pass

HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
PY

step "launch"
python3 "$SCRATCH/server.py" "$PORT" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!
export CRAB_SUPPORT_DIR="$SCRATCH"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 120); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || { tail -20 "$SCRATCH/app.log" >&2 || true; fail "the app never published its discovery file"; }
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

step "surfaces are visible, blocking and cancellable"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the native-surface probe failed"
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

def surfaces(tab):
    data = call("get_surfaces", tab_id=tab)
    assert "__error__" not in data, data
    return data["surfaces"]

def wait_for_surface(tab, kind, timeout=6.0):
    deadline = time.time() + timeout
    last = []
    while time.time() < deadline:
        last = surfaces(tab)
        if any(surface.get("kind") == kind for surface in last):
            return next(surface for surface in last if surface.get("kind") == kind)
        time.sleep(0.1)
    raise AssertionError(f"no {kind} surface; last={last}")

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "native-surfaces-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/index.html")
tab = opened["tab_id"]
time.sleep(2.0)

assert surfaces(tab) == [], surfaces(tab)
print("   a settled tab reports an empty surface list")

# 1. A page-triggered file chooser. The click is real input; the page calls input.click() from the
# handler, which is exactly the path that used to have no defined handling.
handles = call("get_element_handles", tab_id=tab, max_handles=20)
picker = next(element for element in handles["elements"] if element.get("id") == "open-picker")
clicked = call("click", tab_id=tab, handle=picker["handle"])
assert "__error__" not in clicked, clicked
surface = wait_for_surface(tab, "file_chooser")
assert surface["owner"] == "person", surface
assert surface["is_blocking"] is True, surface
assert surface["id"].startswith("ns_file_"), surface
print("   a page-triggered file chooser is reported as a blocking person-owned surface")

blocked = call("get_page_text", tab_id=tab, max_bytes=1024)
assert "__error__" in blocked, blocked
assert "waiting for the person" in blocked["__error__"], blocked
assert surface["id"] in blocked["__error__"], blocked
print("   page work names the pending surface instead of timing out")

cancelled = call("cancel_surface", tab_id=tab, surface_id=surface["id"])
assert "__error__" not in cancelled, cancelled
time.sleep(0.5)
assert surfaces(tab) == [], surfaces(tab)
read = call("get_page_text", tab_id=tab, max_bytes=1024)
assert "__error__" not in read, read
assert "surface fixture ready" in read["text"], read
print("   cancelling the chooser unblocks the page without choosing a file")

# 2. An HTTP authentication challenge on a subresource. It is the same shape: visible, blocking,
# cancellable.
handles = call("get_element_handles", tab_id=tab, max_handles=20)
auth_image = next(element for element in handles["elements"] if element.get("id") == "open-auth-image")
clicked = call("click", tab_id=tab, handle=auth_image["handle"])
assert "__error__" not in clicked, clicked
surface = wait_for_surface(tab, "http_auth")
assert surface["owner"] == "person", surface
assert surface["is_blocking"] is True, surface
assert surface["id"].startswith("ns_auth_"), surface
assert "CrabSmoke" in surface["detail"], surface
assert "127.0.0.1" in surface["detail"], surface
print("   an HTTP auth challenge is reported with its host and realm")

blocked = call("get_page_text", tab_id=tab, max_bytes=1024)
assert "__error__" in blocked, blocked
assert "waiting for the person" in blocked["__error__"], blocked
print("   the auth challenge blocks page work with its own id")

cancelled = call("cancel_surface", tab_id=tab, surface_id=surface["id"])
assert "__error__" not in cancelled, cancelled
time.sleep(0.5)
assert surfaces(tab) == [], surfaces(tab)
print("   cancelling the challenge leaves no credential supplied and no surface pending")

print("PASS")
PY

printf '\n\033[32mPASS\033[0m — every unanswerable native surface is visible, blocking and cancellable\n'
