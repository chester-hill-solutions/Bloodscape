#!/usr/bin/env bash
#
# WS-G S14 — the session-5 VAN-shaped fixture, over the agent surface only.
#
# It exercises create → read → write → verify → delete on a hidden 15 KB model, a visible subject
# and body, a cross-origin iframe, and a page several viewports tall. No CDP is used or enabled.
#
#   ./scripts/van-surface-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape.app ./scripts/van-surface-smoke.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-van.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-van-fixture.XXXXXX") || fail "could not make a fixture directory"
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
<!doctype html><html><head><meta charset="utf-8"><title>VAN-shaped fixture</title></head><body>
<h1>Targeted Email</h1>
<input id="subject" value="">
<textarea id="body"></textarea>
<textarea id="model" name="messageContent.DragAndDropJson" style="display:none"></textarea>
<button id="create">Create message</button>
<button id="save">Save</button>
<button id="delete">Delete</button>
<input id="state" value="idle" readonly>
<iframe id="same" name="same" src="/child.html"></iframe>
<iframe id="cross" name="cross" src="http://localhost:$PORT/child.html?cross=1"></iframe>
<div style="height:2400px;background:linear-gradient(180deg,#eef2ff,#fef3c7)"></div>
<script>
  const model = document.getElementById('model');
  const subject = document.getElementById('subject');
  const body = document.getElementById('body');
  const state = document.getElementById('state');
  const template = { subject: 'Initial subject', body: 'Initial body', payload: 'x'.repeat(15000) };
  document.getElementById('create').onclick = () => {
    model.value = JSON.stringify(template);
    subject.value = template.subject;
    body.value = template.body;
    state.value = 'created';
  };
  document.getElementById('save').onclick = () => {
    try {
      const parsed = JSON.parse(model.value || '{}');
      subject.value = parsed.subject || subject.value;
      body.value = parsed.body || body.value;
      state.value = 'saved:' + subject.value;
    } catch (e) {
      state.value = 'invalid';
    }
  };
  document.getElementById('delete').onclick = () => {
    model.value = '';
    subject.value = '';
    body.value = '';
    state.value = 'deleted';
  };
</script>
</body></html>
HTML

cat >"$FIXTURE/child.html" <<'HTML'
<!doctype html><html><head><meta charset="utf-8"><title>Canvas</title></head><body>
<h2>Canvas</h2>
<textarea id="canvasNote"></textarea>
<button id="canvasButton">Apply</button>
<p id="canvasState">idle</p>
<script>
  document.getElementById('canvasButton').onclick = () => {
    document.getElementById('canvasState').textContent =
      'applied:' + document.getElementById('canvasNote').value;
  };
</script>
</body></html>
HTML

step "launch (CDP off)"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!
export CRAB_SUPPORT_DIR="$SCRATCH"
unset CRAB_CDP || true
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

step "surface-only procedure"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the VAN surface probe failed"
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

def button(tab, text, frame_id=None):
    args = {"tab_id": tab, "max_handles": 50}
    if frame_id:
        args["frame_id"] = frame_id
    handles = call("get_element_handles", **args)
    for element in handles["elements"]:
        if element["role"] == "button" and element["text"] == text:
            return element["handle"]
    raise SystemExit(f"no button {text!r} in {handles}")

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "van-surface", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

# CDP is off for this whole procedure.
capabilities = call("capabilities")
assert capabilities["unmediated_devtools"]["enabled"] is False, capabilities
assert capabilities["unmediated_devtools"]["audited"] is True, capabilities
print("   CDP is off; the surface is the only driving path")

opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/index.html")
tab = opened["tab_id"]
time.sleep(2.5)
print("   opened", tab)

frames = call("list_frames", tab_id=tab, max_frames=32)["frames"]
assert len(frames) == 3, frames
cross = [frame for frame in frames if frame["name"] == "cross"][0]
print("   three frames, cross-origin present")

# Create
call("click", tab_id=tab, handle=button(tab, "Create message"))
time.sleep(0.2)
state = call("get_field", tab_id=tab, selector="#state")["value"]
assert state == "created", state
model = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert model["value_length"] > 15000, model
assert model["is_truncated"] is False, model
created_model = model["value"]
print(f"   created; hidden model is {model['value_length']} bytes")

# Read
subject = call("get_field", tab_id=tab, selector="#subject")["value"]
assert subject == "Initial subject", subject
parsed = json.loads(created_model)
assert parsed["subject"] == "Initial subject", parsed
print("   read the visible subject and parsed the hidden model")

# Write
parsed["subject"] = "Edited subject"
parsed["body"] = "Edited body"
edited = json.dumps(parsed, separators=(",", ":"))
write = call("set_field", tab_id=tab, selector="textarea#model", value=edited)
assert write["verified"] is True, write
assert write["events"] == ["input", "change"], write
call("set_field", tab_id=tab, selector="#subject", value="Edited subject")
call("set_field", tab_id=tab, selector="#body", value="Edited body")
print("   wrote the hidden model and the visible fields")

# Verify through the page's own Save path
call("click", tab_id=tab, handle=button(tab, "Save"))
time.sleep(0.2)
state = call("get_field", tab_id=tab, selector="#state")["value"]
assert state == "saved:Edited subject", state
readback = call("get_field", tab_id=tab, selector="textarea#model", max_bytes=20000)
assert readback["value"] == edited, "the hidden model did not round-trip"
print("   Save read the model; the model round-tripped and the page shows the saved subject")

# Cross-origin frame read/write/verify
note = call("get_field", tab_id=tab, frame_id=cross["id"], selector="#canvasNote")
assert note.get("value") == "", note
call("set_field", tab_id=tab, frame_id=cross["id"], selector="#canvasNote", value="frame note")
call("click", tab_id=tab, handle=button(tab, "Apply", frame_id=cross["id"]))
time.sleep(0.2)
frame_text = call("get_page_text", tab_id=tab, frame_id=cross["id"], limit=1000)["text"]
assert "applied:frame note" in frame_text, frame_text
print("   cross-origin frame read/write/click verified")

# Full-page evidence on the tall fixture
shot = call("screenshot", tab_id=tab, max_pixel_size=4000, full_page="true")
assert shot["is_truncated"] is False, shot
assert shot["page_height"] > 2000, shot
print(f"   full page captured at {shot['page_height']} CSS px")

# Delete
call("click", tab_id=tab, handle=button(tab, "Delete"))
time.sleep(0.2)
state = call("get_field", tab_id=tab, selector="#state")["value"]
assert state == "deleted", state
model = call("get_field", tab_id=tab, selector="textarea#model")
assert model["value"] == "", model
print("   deleted; the model is empty and the saved subject is gone")

f.close(); sock.close()
PY

printf '\n\033[32mPASS\033[0m — create/read/write/verify/delete completed over the surface, no CDP\n'
