#!/usr/bin/env bash
#
# The FIELD-NOTES-10 §4 download fixture: does an ordinary person-profile download land under the
# destination `BrowserController` chooses, or as an extensionless Chromium temp file?
#
#   CRAB_BUNDLE=dist/CrabScape-Download.app ./scripts/download-smoke.sh
#
# The bundle must be a **debug** build: the probe is compiled under `#if DEBUG` like the other
# in-process smoke probes. Build one with:
#
#   CRAB_CONFIGURATION=debug CRAB_BUNDLE_PATH=dist/CrabScape-Download.app ./scripts/bundle.sh
#
# It launches a scratch app and a loopback fixture, never touches the real support directory or
# ~/Downloads, and records the download store and the actual directory contents.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape-Download.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (build a debug bundle; see the header)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-download.XXXXXX") || fail "could not make a scratch directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH"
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
            body = b'''<!doctype html><html><head><meta charset="utf-8"><title>Download fixture</title></head><body>
<a id="download" href="/report.csv" download>Download</a>
<a id="download-blob" href="#" download="photo.jpg">Download blob</a>
<script>
document.getElementById('download-blob').addEventListener('click', function (event) {
  event.preventDefault();
  var bytes = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 16, 74, 70, 73, 70, 0, 1]);
  var url = URL.createObjectURL(new Blob([bytes], { type: 'image/jpeg' }));
  var a = document.createElement('a');
  a.href = url;
  a.download = 'photo.jpg';
  document.body.appendChild(a);
  a.click();
  setTimeout(function () { URL.revokeObjectURL(url); a.remove(); }, 1000);
});
</script>
</body></html>'''
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/report.csv":
            body = b"name,amount\nalpha,1\nbeta,2\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/csv")
            self.send_header("Content-Disposition", 'attachment; filename="report.csv"')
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
export CRAB_DOWNLOAD_SMOKE=1
export CRAB_DOWNLOAD_SMOKE_URL="http://127.0.0.1:$PORT/index.html"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 120); do
    [ -f "$SCRATCH/download-smoke.json" ] && break
    sleep 0.25
done
if [ ! -f "$SCRATCH/download-smoke.json" ]; then
    tail -20 "$SCRATCH/app.log" >&2 || true
    fail "the download probe never reported (is $APP a debug bundle?)"
fi
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

step "what reached disk"
python3 - "$SCRATCH" <<'PY' || fail "the download probe disagreed"
import json, os, sys

support = os.path.realpath(sys.argv[1])
result = json.load(open(os.path.join(support, "download-smoke.json")))
print(json.dumps(result, indent=2, sort_keys=True))

assert result.get("status") == "completed", result
assert result.get("count") == 2, result
items = result.get("items", [])
names = sorted(item.get("file_name") for item in items)
assert names == ["photo.jpg", "report.csv"], result
assert all(item.get("state") == "completed" for item in items), result
assert all(item.get("exists") is True for item in items), result
downloads = os.path.join(support, "downloads")
assert all(os.path.realpath(item.get("destination", "")).startswith(downloads) for item in items), result
assert "report.csv" in result.get("contents", []), result
assert "photo.jpg" in result.get("contents", []), result

# The field-note failure mode: a hidden `.com.chesterhillsolutions.crabscape.*` sibling.
temps = [name for name in result.get("contents", []) if name.startswith(".")]
assert not temps, "a Chromium temp file survived the download: " + ", ".join(temps)
print("both downloads are under their chosen names; no temp dotfile remains")
PY

printf '\n\033[32mPASS\033[0m — an ordinary person-profile download lands under its chosen name\n'
