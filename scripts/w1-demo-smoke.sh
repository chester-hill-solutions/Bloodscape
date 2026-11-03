#!/usr/bin/env bash
#
# The W1 gate's live demo probe (gate G1): the five cheap-read features, driven over the real
# agent surface against a real CEF page, so the gate shows them working rather than reporting
# that their unit tests pass.
#
#   ./scripts/w1-demo-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-W1.app ./scripts/w1-demo-smoke.sh
#
# What it proves, in the order a client would meet them:
#   1. `grep_page` with output=file returns a **path** under this session's own directory, not the
#      match body, and the file is real, 0600, and contains the framed matches.
#   2. `get_page_text` reconstructs the page across `offset`/`next_offset` byte slices: the
#      concatenation of the paged reads equals the same span of one unpaged read.
#   3. `read_table` walks a 1 000-row table in ten calls of 100, with no dropped or repeated row,
#      and never returns the `<tfoot>` total as data.
#   4. `is_clipped`/`in_viewport` arrive on a normal element read, beside the `viewport` they were
#      judged against, so a caller can see that an element is off screen without a screenshot.
#   5. `set_pane_width width_px=900` is stored on the pane, survives a relaunch of the app against
#      the same support directory, and is reported by `list_spaces` afterwards.
#
# The bundle defaults to a dedicated one, NOT `dist/CrabScape.app`: that is the bundle the person
# runs, and `scripts/bundle.sh` removes its target on every rebuild, so a demo defaulted there
# would destroy a running installation.
#
# The support directory is scratch: nothing here reads or writes the real one, and no CDP or
# file:// is used (DEC-15: file URLs resolve to navigate:file, held for person confirmation).
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape-W1.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (build one: CRAB_BUNDLE=$APP ./scripts/bundle.sh)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-w1.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-w1-fixture.XXXXXX") || fail "could not make a fixture directory"
APP_PID=""
SERVER_PID=""
cleanup() {
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH" "$FIXTURE"
}
trap cleanup EXIT

step "fixtures"
cp scripts/fixtures/menu.html scripts/fixtures/form.html scripts/fixtures/table.html "$FIXTURE"/ \
    || fail "could not copy the committed fixtures"
# The 1 000-row page is generated rather than committed, and the generator is the same one
# run-smoke.sh uses: fixed arithmetic, no randomness, and a footer string ("TOTAL: 1000
# departures") that no data row contains.
python3 - "$FIXTURE/table-1000.html" <<'PY' || fail "could not generate the 1 000-row table"
import sys

path = sys.argv[1]
rows = []
for i in range(1, 1001):
    rows.append(
        "<tr><td>DEP-%04d</td><td>%s</td><td>Operator %d</td><td>Row %d of 1000</td></tr>"
        % (i, "North terminal" if i % 2 else "Conference venue", (i - 1) % 7 + 1, i)
    )
page = "\n".join([
    "<!doctype html>",
    '<html lang="en">',
    '<head><meta charset="utf-8"><title>Departures — 1000 rows</title></head>',
    "<body>",
    "<h1>Departures — 1000 rows</h1>",
    '<table id="departures">',
    "<thead><tr><th>Departure</th><th>From</th><th>Operator</th><th>Notes</th></tr></thead>",
    "<tbody>",
    "\n".join(rows),
    "</tbody>",
    '<tfoot><tr><td colspan="4">TOTAL: 1000 departures</td></tr></tfoot>',
    "</table>",
    "</body>",
    "</html>",
    "",
])
with open(path, "w") as handle:
    handle.write(page)
print("   wrote %s — 1000 data rows, thead/tbody/tfoot" % path)
PY

PORT=$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
) || fail "could not choose a loopback port"

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!

# `launch` is called twice on purpose: the pane-width probe is only meaningful if the setting
# outlives the process that stored it.
launch() {
    export CRAB_SUPPORT_DIR="$SCRATCH"
    "$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
    APP_PID=$!
    for _ in $(seq 1 80); do
        [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
        sleep 0.25
    done
    [ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
    printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"
}

step "launch"
launch

step "the five W1 probes"
PORT="$PORT" SUPPORT="$SCRATCH" python3 - <<'PY' || fail "a W1 demo probe failed"
import json, os, socket, stat, sys, time

support = os.environ["SUPPORT"]
port = os.environ["PORT"]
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
        raise SystemExit(f"{name} refused: {text}")
    envelope = json.loads(text)
    return json.loads(envelope["data"]) if "data" in envelope else envelope

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "w1-demo", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

base = f"http://127.0.0.1:{port}"

# --- 1. grep_page returns a path, not a body -----------------------------------
menu = call("open_tab", url=f"{base}/menu.html")
menu_tab = menu["tab_id"]
time.sleep(2.0)
inline = call("grep_page", tab_id=menu_tab, query="More actions", max_matches=5)
assert "matches" in inline, inline
assert inline["total"] >= 1, inline
print(f"   1a grep_page inline -> {len(inline['matches'])} match(es), total {inline['total']}")

spilled = call("grep_page", tab_id=menu_tab, query="More actions", max_matches=5, output="file")
assert "path" in spilled and "bytes" in spilled, spilled
assert "matches" not in spilled, "output=file must not also return the body"
path = spilled["path"]
assert os.path.isfile(path), f"grep_page file does not exist: {path}"
assert os.path.commonpath([os.path.realpath(path), os.path.realpath(support)]) == os.path.realpath(support), \
    f"grep_page wrote outside the session's support directory: {path}"
mode = stat.S_IMODE(os.stat(path).st_mode)
assert mode == 0o600, f"grep_page file mode is {oct(mode)}, expected 0o600"
body = open(path).read()
assert "More actions" in body, f"grep_page file does not carry the match: {body[:200]}"
print(f"   1b grep_page output=file -> {path} ({spilled['bytes']} B, mode 0600)")

# --- 2. get_page_text reconstructs across offsets -------------------------------
# The unpaged read is the control: the paged reads must reproduce the same span of the same
# document, byte for byte, with one mutation_gen throughout.
whole = call("get_page_text", tab_id=menu_tab, limit=8192)
span = whole["text"]
gen = whole.get("mutation_gen")
assert span, whole
chunks = []
offset = 0
guard = 0
while True:
    guard += 1
    assert guard < 200, "get_page_text paging did not terminate"
    kwargs = {"tab_id": menu_tab, "limit": 64, "offset": offset}
    if offset > 0:
        kwargs["mutation_gen"] = gen
    page = call("get_page_text", **kwargs)
    assert page.get("mutation_gen") == gen, (page.get("mutation_gen"), gen)
    assert page["offset"] == offset, (page["offset"], offset)
    assert page["status"] != "stale", "the page moved under the paged read"
    chunks.append(page["text"])
    if page["status"] != "more":
        break
    offset = page["next_offset"]
rebuilt = "".join(chunks)
# The unpaged read is itself bounded, so compare the overlap: the paged run must agree with the
# control for every byte it returned, and it must have advanced past the first slice.
assert rebuilt[: min(len(rebuilt), len(span))] == span[: min(len(rebuilt), len(span))], \
    "paged get_page_text disagrees with the unpaged read over the same span"
assert len(rebuilt) >= len(span) or whole.get("next_offset") is not None, \
    "paging stopped short of the unpaged read without saying why"
print(f"   2  get_page_text -> {len(chunks)} slices, {len(rebuilt)} B reconstructed, mutation_gen {gen}")

# --- 3. read_table walks 1 000 rows in ten calls -------------------------------
table = call("open_tab", url=f"{base}/table-1000.html")
table_tab = table["tab_id"]
time.sleep(2.0)
rows = []
offset = 0
calls = 0
table_gen = None
while True:
    calls += 1
    assert calls <= 12, "read_table took more than 12 calls for 1 000 rows"
    page = call("read_table", tab_id=table_tab, offset=offset, limit=100)
    if table_gen is None:
        table_gen = page.get("mutation_gen")
        assert page["headers"] == ["Departure", "From", "Operator", "Notes"], page["headers"]
    assert page.get("mutation_gen") == table_gen, "the table moved under the read"
    rows.extend(page["rows"])
    if not page["truncated"]:
        break
    offset = page["next_offset"]
assert len(rows) == 1000, f"expected 1000 data rows, got {len(rows)}"
first_cell = lambda row: row[0]["text"]
assert first_cell(rows[0]) == "DEP-0001", rows[0]
assert first_cell(rows[-1]) == "DEP-1000", rows[-1]
assert all("TOTAL:" not in cell["text"] for row in rows for cell in row), "a tfoot total came back as data"
assert len({first_cell(row) for row in rows}) == 1000, "a row was repeated or dropped"
print(f"   3  read_table -> {len(rows)} rows in {calls} calls, headers {rows and 'ok'}, no footer")

# --- 4. is_clipped is visible without a screenshot ------------------------------
# A 1 000-row table is taller than any viewport, so the scoped read necessarily contains both
# kinds: the cells at the top are on screen and the ones further down are not. Asking for enough
# handles is what makes the probe depend on the page's height rather than on a lucky viewport.
handles = call("get_element_handles", tab_id=table_tab, selector="td", max_handles=1000)
assert "viewport" in handles, "the read omitted the viewport it judged the flags against"
viewport = handles["viewport"]
assert viewport["width"] > 0 and viewport["height"] > 0, viewport
assert all("in_viewport" in e and "is_clipped" in e for e in handles["elements"]), handles
clipped = [e for e in handles["elements"] if e["is_clipped"]]
onscreen = [e for e in handles["elements"] if e["in_viewport"]]
assert clipped, "no element read as clipped on a 1 000-row table"
assert onscreen, "every cell read as clipped, which would make the flag useless"
print(f"   4  get_element_handles -> viewport {viewport['width']}x{viewport['height']}, "
      f"{len(clipped)} clipped, {len(onscreen)} in viewport")

# --- 5. set_pane_width stores an exact width ----------------------------------
# The tab is in this session's own space, which is the only place a pane-width write is allowed.
written = call("set_pane_width", tab_id=menu_tab, width="1024", width_px=900)
assert written.get("width_px") == 900, written
spaces = call("list_spaces")
panes = [p for s in spaces["spaces"] for p in s["panes"]]
mine = [p for p in panes if p["item_id"] == menu_tab]
assert mine, f"no pane shows {menu_tab}: {panes}"
assert mine[0].get("width_px") == 900, mine[0]
print(f"   5a set_pane_width -> width_px {mine[0]['width_px']} on pane {mine[0]['id']}")
PY

step "relaunch"
# The relaunch is the probe: a width that only lives in the running process is not stored.
kill "$APP_PID" 2>/dev/null || true
wait "$APP_PID" 2>/dev/null || true
sleep 1
# Remove the discovery files first: `launch` waits for them, and the ones the first process wrote
# would otherwise satisfy that wait before the new process has published anything.
rm -f "$SCRATCH/agent-surface.json" "$SCRATCH/agent-status.json"
launch

step "the width survived"
PORT="$PORT" SUPPORT="$SCRATCH" python3 - <<'PY' || fail "the pane width did not survive relaunch"
import json, os, socket

support = os.environ["SUPPORT"]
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
        raise SystemExit(f"{name} refused: {text}")
    envelope = json.loads(text)
    return json.loads(envelope["data"]) if "data" in envelope else envelope

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "w1-demo-relaunch", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

spaces = call("list_spaces")
panes = [p for s in spaces["spaces"] for p in s["panes"]]
measured = [p for p in panes if p.get("width_px") is not None]
assert measured, f"no pane reports a custom width after relaunch: {panes}"
assert all(p["width_px"] == 900 for p in measured), measured
print(f"   5b relaunch -> width_px {measured[0]['width_px']} still stored on {len(measured)} pane(s)")
PY

printf '\n\033[32mW1 DEMO PROBES PASSED\033[0m — five features, one live surface\n'
