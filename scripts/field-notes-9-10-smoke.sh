#!/usr/bin/env bash
#
# The FIELD-NOTES-9/10 acceptance fixture, against real CEF:
#
#   * `get_element_handles(selector=…)` makes repeated **plain-text** rows addressable — one handle
#     per row, with tag/id/name identity — and a handle for a non-interactive row still clicks.
#   * `set_field` refuses a `<select>` value no option holds, before mutating the control, and names
#     `select_option` as the repair.
#   * `screenshot` reports the captured area in CSS pixels, and the ratio maps back to a DOM point
#     (checked against the page's own native box at a non-default zoom).
#
#   ./scripts/field-notes-9-10-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-FieldNotes10.app ./scripts/field-notes-9-10-smoke.sh
#
# It launches a scratch app and a loopback fixture server. It never touches the real support
# directory, never downloads a file and never uses CDP.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-fn910.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-fn910-fixture.XXXXXX") || fail "could not make a fixture directory"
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
<head><meta charset="utf-8"><title>Rows fixture</title></head>
<style>
  body { margin: 0; font-family: sans-serif; }
  #viewport { width: 100%; height: 4px; }
  .row { display: block; padding: 8px; border-bottom: 1px solid #ddd; cursor: pointer; }
</style>
<body>
  <div id="viewport"></div>
  <div id="rows">
    <strong class="row" id="row-1" name="alpha">Q3 report.xlsx</strong>
    <strong class="row" id="row-2" name="beta">Q4 report.xlsx</strong>
    <strong class="row" id="row-3" name="gamma">Notes.docx</strong>
  </div>
  <input id="clicked" value="none">
  <input id="shortcut" placeholder="shortcut target">
  <input id="keymark" value="none">
  <select id="q">
    <option value="111">Question A</option>
    <option value="222" selected>Question B</option>
  </select>
  <div id="tail" style="height: 2400px"></div>
  <script>
    Array.prototype.forEach.call(document.querySelectorAll('.row'), function (row) {
      row.addEventListener('click', function () {
        document.getElementById('clicked').value = row.id;
      });
    });
    document.getElementById('shortcut').addEventListener('keydown', function (event) {
      document.getElementById('keymark').value =
        String(event.key) + '|' + String(event.metaKey) + '|' + String(event.altKey);
    });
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

step "scoped rows, select refusal, and the screenshot mapping"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the surface probe failed"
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

def outline(tab):
    data = call("get_dom_outline", tab_id=tab, max_nodes=400)
    return {node.get("id"): node for node in data["nodes"] if node.get("id")}

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "field-notes-9-10-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/index.html")
tab = opened["tab_id"]
time.sleep(2.0)

# 1. A scoped read addresses every plain-text row, with identity.
rows = call("get_element_handles", tab_id=tab, selector=".row", max_handles=10)
assert "__error__" not in rows, rows
assert len(rows["elements"]) == 3, rows
ids = [element.get("id") for element in rows["elements"]]
assert ids == ["row-1", "row-2", "row-3"], ids
for element in rows["elements"]:
    assert element["role"] == "passage", element
    assert element["tag"] == "strong", element
assert [element.get("name") for element in rows["elements"]] == ["alpha", "beta", "gamma"], rows
print("   three plain-text rows are addressable with tag/id/name")

# The unscoped read is still the interactive list: no row is on it.
interactive = call("get_element_handles", tab_id=tab, max_handles=50)
assert all(element.get("id") not in ids for element in interactive["elements"]), interactive
print("   the interactive read is unchanged")

# A handle for a non-interactive row still delivers a real click.
row_two = next(element for element in rows["elements"] if element.get("id") == "row-2")
clicked = call("click", tab_id=tab, handle=row_two["handle"])
assert "__error__" not in clicked, clicked
time.sleep(0.4)
marker = call("get_field", tab_id=tab, selector="#clicked")
assert marker.get("value") == "row-2", marker
print("   a passage handle clicked the row the page saw")

# An invalid scope is refused by name, not reported as an empty page.
bad = call("get_element_handles", tab_id=tab, selector=".not(", max_handles=10)
assert "__error__" in bad and "not valid CSS" in bad["__error__"], bad
print("   an invalid scope is refused as invalid CSS")

# 2. A select write with no matching option is refused before mutating.
before = call("get_field", tab_id=tab, selector="#q")
assert before.get("selected") == ["222"], before
refused = call("set_field", tab_id=tab, selector="#q", value="999")
assert "__error__" in refused, refused
assert "no option has value" in refused["__error__"], refused
assert "select_option" in refused["__error__"], refused
after = call("get_field", tab_id=tab, selector="#q")
assert after.get("selected") == ["222"], after
print("   an unmatched select value is refused and the selection survives")

written = call("set_field", tab_id=tab, selector="#q", value="111")
assert written.get("verified") is True, written
assert call("get_field", tab_id=tab, selector="#q").get("selected") == ["111"]
print("   a matching select value still writes and verifies")

# A site shortcut: the page must see the character AND the modifiers.
handles = call("get_element_handles", tab_id=tab, max_handles=100)
shortcut = next(element for element in handles["elements"] if element.get("id") == "shortcut")
pressed = call("press_key", tab_id=tab, handle=shortcut["handle"], key="e", modifiers="cmd")
assert "__error__" not in pressed, pressed
time.sleep(0.4)
mark = call("get_field", tab_id=tab, selector="#keymark")
assert mark.get("value") == "e|true|false", mark
print("   press_key delivered e with meta to the page")

# 3. The screenshot reports the CSS area, and both conversions hold at a non-default zoom.
call("set_zoom", tab_id=tab, level=1)  # 1.2x, so CSS and native points must differ
time.sleep(0.8)
info = call("get_tab", tab_id=tab)
zoom = (info.get("live") or {}).get("zoom_factor") or 1.0
assert abs(zoom - 1.2) < 0.01, info

nodes = outline(tab)
css_width = nodes["viewport"]["width"]  # the outline is in CSS points
native_width = call("get_element_handles", tab_id=tab, selector="#viewport", max_handles=1)["elements"][0]["box"]["width"]
shot = call("screenshot", tab_id=tab, max_pixel_size=1200)
assert "__error__" not in shot, shot
assert shot.get("css_width") and shot.get("css_height"), shot
# The viewport capture is the view, which may include a classic scrollbar gutter: the page's content
# box is narrower by that gutter, and a content point still converts with css_width / width.
assert shot["css_width"] >= css_width, (shot["css_width"], css_width)
assert shot["css_width"] - css_width <= 20, "only a scrollbar gutter may separate the view from the content box"
assert abs(shot["width"] / shot["height"] - shot["css_width"] / shot["css_height"]) < 0.01, shot
assert 0 <= shot["css_width"] * zoom - native_width <= 20, (shot["css_width"], zoom, native_width)
print(f"   css_width {shot['css_width']} covers content {css_width:.0f} + scrollbar; x{zoom} vs native {native_width:.0f}")

# Take a point inside row-3, express it as a screenshot pixel with the reported ratio, convert it
# back, and click there. The row's own listener proves the converted point landed on the row.
row_three = next(node for node in outline(tab).values() if node.get("id") == "row-3")
css_x = row_three["x"] + row_three["width"] / 2
css_y = row_three["y"] + row_three["height"] / 2
pixel_x = css_x * shot["width"] / shot["css_width"]
pixel_y = css_y * shot["height"] / shot["css_height"]
converted_x = pixel_x * shot["css_width"] / shot["width"]
converted_y = pixel_y * shot["css_height"] / shot["height"]
clicked_at = call("click_at", tab_id=tab, x=round(converted_x, 1), y=round(converted_y, 1))
assert "__error__" not in clicked_at, clicked_at
time.sleep(0.4)
assert call("get_field", tab_id=tab, selector="#clicked").get("value") == "row-3"
print("   a screenshot pixel converted through css_width and clicked the intended row")

# The full-page path reports the document's own CSS size; y is document-relative, not a click point.
full = call("screenshot", tab_id=tab, max_pixel_size=1200, full_page="true")
assert "__error__" not in full, full
assert full["page_height"] >= 2400, full
assert full["css_height"] == full["captured_height"], full
assert abs(full["css_width"] - css_width) <= 3, (full["css_width"], css_width)
assert abs(full["width"] / full["height"] - full["css_width"] / full["css_height"]) < 0.01, full
assert max(full["width"], full["height"]) <= 1200, "max_pixel_size still bounds the delivered image"
print(f"   full page css {full['css_width']}x{full['css_height']} == content width and captured height")

f.close()
sock.close()
PY

printf '\n\033[32mPASS\033[0m — scoped row handles, select refusal, and screenshot CSS mapping behaved\n'
