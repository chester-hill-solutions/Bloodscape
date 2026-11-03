#!/usr/bin/env bash
#
# The W0 gate's `run` acceptance check (I1a's fixtures exercising FND-1's executor, DEC-15/DEC-26):
# ONE tools/call to `run` carries three steps — open a tab, click the menu's summary, click its
# first item — and a get_page_text afterwards proves the click landed. The page's own marker
# (MENU-ACTION-RECORDED: export) is the evidence, so the smoke depends on no `change`/`outcome`/
# `call_id` field: those are FND-2, a later slice, and this script has to stay runnable without
# them. Until FND-1 lands it fails by name — "Unknown tool: run" — which is the honest result for
# a bundle that predates the executor.
#
#   ./scripts/run-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Doctor.app ./scripts/run-smoke.sh
#
# It launches a scratch app and a loopback fixture server (the committed pages in
# scripts/fixtures/ plus a generated 1 000-row table) and never touches the real support
# directory. It never uses CDP and never uses file:// — DEC-15: file URLs resolve to
# navigate:file, which the policy engine holds behind person confirmation, so no automated test
# could drive them.
#
# Why the discovery dance before the run: a run step cannot consume another step's result until
# `$ref` arrives (A1, a later wave), so the tab id and every handle the run will click must be
# known when the envelope is built. The menu's items are invisible while the details is closed —
# an element with no box is not addressable — so the smoke opens the menu once with a standalone
# click, reads the item handles, and closes it again. The two standalone clicks are setup, not
# the thing under test; the run is then what actually opens the menu and clicks the item.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-run.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-run-fixture.XXXXXX") || fail "could not make a fixture directory"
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
# One server root serves everything: the committed pages copied in, plus the generated big table.
cp scripts/fixtures/menu.html scripts/fixtures/form.html scripts/fixtures/table.html "$FIXTURE"/ \
    || fail "could not copy the committed fixtures"
# The 1 000-row page is generated rather than committed (W0-4: do not commit a 1000-row file).
# Fixed arithmetic, no randomness, no seed: two runs serve byte-identical pages. The footer cell
# reads "TOTAL: 1000 departures" — a string no data row contains — so a reader can tell the footer
# from a data row by text alone.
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

step "run tool"
PORT="$PORT" python3 - "$SCRATCH" <<'PY' || fail "the run probe failed"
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
    "clientInfo": {"name": "run-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

# --- Discovery, before the run -------------------------------------------------
# A run step cannot consume another step's result yet ($ref is A1, a later wave), so the tab and
# every handle the run will click have to be minted first. The items are invisible while the
# details is closed, so: open the menu once, read the item handles, close it again.
opened = call("open_tab", url=f"http://127.0.0.1:{os.environ['PORT']}/menu.html")
assert "__error__" not in opened, opened
tab = opened["tab_id"]
print(f"   open_tab -> {tab}")
time.sleep(2.0)

summary = call("get_element_handles", tab_id=tab, selector="#menu-summary", max_handles=5)
assert "__error__" not in summary, summary
assert len(summary["elements"]) == 1, summary
summary_handle = summary["elements"][0]["handle"]
print(f"   get_element_handles -> summary {summary_handle}")

menu_opened = call("click", tab_id=tab, handle=summary_handle)
assert "__error__" not in menu_opened, menu_opened
print("   click(summary) -> menu open, items addressable")
time.sleep(0.4)
items = call("get_element_handles", tab_id=tab, selector="#menu button", max_handles=10)
assert "__error__" not in items, items
assert len(items["elements"]) == 5, items
first = next((e for e in items["elements"] if e.get("id") == "action-export"), None)
assert first is not None, items
print(f"   get_element_handles -> {len(items['elements'])} items; Export is {first['handle']}")

menu_closed = call("click", tab_id=tab, handle=summary_handle)
assert "__error__" not in menu_closed, menu_closed
time.sleep(0.4)
print("   click(summary) -> menu closed, ready for the run")

# --- The run: one call, three steps ---------------------------------------------
# The steps argument is a JSON *string* (the transport refuses arrays and objects). Step 1 opens
# a tab — FND-1's own acceptance is "run opens a tab" — and steps 2-3 act in the discovery tab,
# because without $ref the run cannot address a tab its own earlier step opened.
steps = json.dumps([
    {"tool": "open_tab", "arguments": {"url": f"http://127.0.0.1:{os.environ['PORT']}/menu.html"}},
    {"tool": "click", "arguments": {"tab_id": tab, "handle": summary_handle}},
    {"tool": "click", "arguments": {"tab_id": tab, "handle": first["handle"]}},
])
print(f"   run steps: {steps}")
run = call("run", steps=steps)
if "__error__" in run:
    raise SystemExit(
        "the `run` tool refused the call: " + run["__error__"].strip()
        + " — this bundle has no run executor (FND-1); rebuild the bundle and run the smoke again"
    )
elapsed = run.get("elapsed_ms")
print("   run -> status " + repr(run.get("status")) + (f" in {elapsed} ms" if elapsed is not None else ""))
for entry in run.get("steps") or []:
    outcome = "ok" if entry.get("ok") else "FAILED"
    detail = f" — {entry['error']}" if entry.get("error") else ""
    print(f"   step {entry.get('index')} {entry.get('tool')}: {outcome}{detail}")
assert run.get("status") == "ok", run
assert len(run.get("steps") or []) == 3, run
assert all(entry.get("ok") for entry in run["steps"]), run

# --- The evidence: the page's own marker, read back as text ----------------------
time.sleep(0.4)
page = call("get_page_text", tab_id=tab)
assert "__error__" not in page, page
marker = "MENU-ACTION-RECORDED: export"
assert marker in page["text"], page["text"][:400]
print(f"   get_page_text -> contains {marker!r}")

f.close()
sock.close()
PY

printf '\n\033[32mPASS\033[0m — one run opened the menu and clicked Export; the page text carries the marker\n'
