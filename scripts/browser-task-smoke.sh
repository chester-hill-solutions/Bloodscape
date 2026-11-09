#!/usr/bin/env bash
#
# The PR tier's real-browser task: read a page, act on it, verify by re-reading, upload a file from
# the person's inbox, reach the native chooser and leave that file to the person, close it, and
# prove nothing leaked.
#
#   ./scripts/browser-task-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape.app ./scripts/browser-task-smoke.sh
#
# This is the half of the blocking gate that drives a *user task* rather than a boundary fixture.
# `release-boundary-smoke.sh` proves the refusals and the audit; this proves the loop an agent
# actually performs, against a local page and the real app. It deliberately uses no CDP, no
# network, no model and no native UI: the MCP socket is the only path.
#
# It is not in `check.sh`. That gate is offline by charter (`.plan/agent-benchmark.md` §10);
# a bundle build and a running app belong in the separate blocking workflow
# (`.github/workflows/browser.yml`).
#
# **Bounded, and honestly so.** The fixture server is local and deterministic. Waits are hang
# detectors, not latency budgets: a real app answers in milliseconds, and the numbers are far
# past any answer so a loaded CI runner cannot fail the gate while a wedged app still does.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-task.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-task-fixture.XXXXXX") || fail "could not make a fixture directory"
APP_PID=""
SERVER_PID=""
# The workflow sets this to a directory it uploads when the step fails. The scratch tree is
# deliberately removed on success, so the evidence has to be copied out first.
EVIDENCE="${CRAB_BROWSER_GATE_EVIDENCE:-}"

cleanup() {
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    if [ -n "$APP_PID" ]; then wait "$APP_PID" 2>/dev/null || true; fi
    if [ -n "$EVIDENCE" ] && [ -d "$SCRATCH" ]; then
        mkdir -p "$EVIDENCE"
        cp "$SCRATCH/app.log" "$EVIDENCE/task-app.log" 2>/dev/null || true
        cp "$SCRATCH/audit.jsonl" "$EVIDENCE/task-audit.jsonl" 2>/dev/null || true
        cp "$SCRATCH/server.log" "$EVIDENCE/task-server.log" 2>/dev/null || true
    fi
    rm -rf "$SCRATCH" "$FIXTURE"
}
trap cleanup EXIT

step "fixture"
cp scripts/fixtures/browser-gate.html "$FIXTURE/index.html" || fail "could not copy the fixture"
# The person's half of an upload: put the file in the inbox before the app starts. The debug bundle
# pre-grants `upload:file` for this gate (`CRAB_AGENT_UPLOAD=1`); a release bundle ignores it and
# the call is denied, which is the honest failure this smoke reports.
UPLOAD_NAME="gate.txt"
UPLOAD_CONTENT="BROWSER-GATE-FILE-CONTENT"
mkdir -p "$SCRATCH/agent-uploads" || fail "could not make the upload inbox"
printf '%s\n' "$UPLOAD_CONTENT" > "$SCRATCH/agent-uploads/$UPLOAD_NAME" || fail "could not write the upload fixture"
UPLOAD_BYTES=$(wc -c < "$SCRATCH/agent-uploads/$UPLOAD_NAME" | tr -d ' ') || fail "could not measure the upload fixture"
PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
) || fail "could not choose a loopback port"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!
printf '   fixture on 127.0.0.1:%s\n' "$PORT"

step "launch with a disposable support directory"
export CRAB_SUPPORT_DIR="$SCRATCH"
# The debug-only pre-grant the gate uses instead of a person approving `request_permission`. A
# release build cannot read it; the workflow builds a debug bundle deliberately.
export CRAB_AGENT_UPLOAD=1
# An inherited opt-in must not change what this gate is testing: CDP would be a second driving
# path, tier-2 would bind a port, and the slim catalogue would remove verbs the task needs.
unset CRAB_CDP CRAB_AGENT_HTTP CRAB_AGENT_HTTP_TOKEN CRAB_AGENT_CATALOGUE || true
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
# 60 s is a hang detector: a real app publishes this file in a second or two, even on a loaded
# runner. A refused CRAB_SUPPORT_DIR would fall back to the real directory and time out here,
# which is why the refusal line is checked separately below.
for _ in $(seq 1 240); do
    [ -f "$SCRATCH/agent-surface.json" ] && break
    sleep 0.25
done
if [ ! -f "$SCRATCH/agent-surface.json" ]; then
    tail -30 "$SCRATCH/app.log" >&2 || true
    fail "the app never published agent-surface.json in the scratch support directory"
fi
if grep -q "crab support directory:" "$SCRATCH/app.log"; then
    grep "crab support directory:" "$SCRATCH/app.log" >&2 || true
    fail "the app refused the scratch support directory; the run would touch the real one"
fi
printf '   app pid %s, discovery in %s\n' "$APP_PID" "$SCRATCH"

step "read, act, verify, close"
python3 - "$SCRATCH" "$PORT" "$UPLOAD_NAME" "$UPLOAD_BYTES" <<'PY' || fail "the browser task failed"
import json, os, socket, sys, time

support, port = sys.argv[1], int(sys.argv[2])
upload_name, upload_bytes = sys.argv[3], int(sys.argv[4])
discovery = json.load(open(os.path.join(support, "agent-surface.json")))
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(discovery["mcpSocketPath"])
f = s.makefile("rwb", buffering=0)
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
            raise SystemExit("the agent socket closed before the reply")
        obj = json.loads(line)
        if obj.get("id") != next_id:
            continue
        if "error" in obj:
            raise SystemExit(obj["error"])
        return obj["result"]

def call(tool, **arguments):
    result = request("tools/call", {
        "name": tool,
        "arguments": {k: str(v) for k, v in arguments.items()},
    })
    text = result["content"][0]["text"]
    if result.get("isError"):
        return {"__error__": text}
    envelope = json.loads(text)
    return json.loads(envelope["data"]) if "data" in envelope else envelope

def page_text(tab):
    return call("get_page_text", tab_id=tab, limit=4096).get("text", "")

def surfaces(tab):
    data = call("get_surfaces", tab_id=tab)
    assert "__error__" not in data, data
    return data["surfaces"]

def wait_for_surface(tab, kind):
    deadline = time.time() + 30
    last = []
    while time.time() < deadline:
        last = surfaces(tab)
        for surface in last:
            if surface.get("kind") == kind:
                return surface
        time.sleep(0.2)
    raise SystemExit(f"no {kind} surface; last={last}")

def wait_for(tab, marker, label):
    # A hang detector, not a latency budget: the local page answers in milliseconds, and 30 s is
    # far past any honest answer while still failing a page that never renders.
    deadline = time.time() + 30
    last = ""
    while time.time() < deadline:
        last = page_text(tab)
        if marker in last:
            return
        time.sleep(0.2)
    raise SystemExit(f"{label}: {marker!r} never appeared; last page read: {last[:300]!r}")

request("initialize", {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "browser-task-smoke", "version": "1"},
})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{port}/index.html")
tab = opened["tab_id"]
wait_for(tab, "BROWSER-GATE-PAGE", "read")
print("   read the page the gate opened")

handles = call("get_element_handles", tab_id=tab, selector="#act", max_handles=5)["elements"]
assert len(handles) == 1, handles
act = handles[0]["handle"]
call("click", tab_id=tab, handle=act)
wait_for(tab, "BROWSER-GATE-ACTED", "verify by re-reading")
print("   clicked, and the page's own marker changed on a fresh read")

# The agent-driven upload: a file the person placed in the inbox, named by the agent, assigned to
# the page's file input. The page's own change handler is the evidence.
upload = call("upload_file", tab_id=tab, selector="#upload", name=upload_name)
assert "__error__" not in upload, upload
assert upload["verified"] is True, upload
assert upload["name"] == upload_name, upload
assert upload["bytes"] == upload_bytes, upload
assert "input" in upload["events"] and "change" in upload["events"], upload
wait_for(tab, f"BROWSER-GATE-UPLOADED: {upload_name}:{upload_bytes}", "upload")
print(f"   uploaded {upload_name} ({upload_bytes} bytes) from the inbox; the page saw it")

# The native chooser is still person-owned. The click is real input and the page opens the
# chooser; it blocks page work while open, and is cancellable. The agent never supplies this path.
pick = call("get_element_handles", tab_id=tab, selector="#pick", max_handles=5)["elements"]
assert len(pick) == 1, pick
call("click", tab_id=tab, handle=pick[0]["handle"])
surface = wait_for_surface(tab, "file_chooser")
assert surface["owner"] == "person", surface
assert surface["is_blocking"] is True, surface
assert surface["id"].startswith("ns_file_"), surface
print("   the upload control raised a blocking person-owned file chooser")

blocked = call("get_page_text", tab_id=tab, limit=1024)
assert "__error__" in blocked, blocked
assert "waiting for the person" in blocked["__error__"], blocked
assert surface["id"] in blocked["__error__"], blocked
print("   page work names the surface instead of timing out")

cancelled = call("cancel_surface", tab_id=tab, surface_id=surface["id"])
assert "__error__" not in cancelled, cancelled
deadline = time.time() + 30
while time.time() < deadline:
    if not surfaces(tab):
        break
    time.sleep(0.2)
assert surfaces(tab) == [], surfaces(tab)
assert "BROWSER-GATE-ACTED" in page_text(tab)
print("   cancelled without choosing a file; the page is readable again")

call("close_tab", tab_id=tab)
tabs = call("list_tabs")["tabs"]
assert all(t.get("tab_id") != tab for t in tabs), tabs
print("   the closed tab is gone from list_tabs")

gone = call("get_page_text", tab_id=tab, limit=256)
assert "__error__" in gone, gone
assert "No tab" in gone["__error__"] or "no tab" in gone["__error__"], gone
print("   reading the closed tab is refused, not answered from a stale session")

f.close(); s.close()
PY

step "quit and confirm nothing leaked"
kill -TERM "$APP_PID" 2>/dev/null || true
# 20 s is a hang detector for the graceful quit; `read-only-smoke.sh` uses the same ceiling.
#
# `kill -0` is not enough: a non-interactive shell leaves an exited background child as a
# zombie until `wait`, and `kill -0` succeeds for a zombie. `ps` shows `Z`, which is the fact we
# actually want — the process has stopped running, whether or not it has been reaped yet.
for _ in $(seq 1 80); do
    state=$(ps -o stat= -p "$APP_PID" 2>/dev/null || true)
    [ -z "$state" ] && break
    case "$state" in Z*) break ;; esac
    sleep 0.25
done
state=$(ps -o stat= -p "$APP_PID" 2>/dev/null || true)
if [ -n "$state" ]; then
    case "$state" in Z*) ;; *) fail "the app did not quit within 20 s" ;; esac
fi
wait "$APP_PID" 2>/dev/null || true
APP_PID=""

# The audit is a record of digests, never page text or the page's URL. This is the same promise
# the boundary smoke checks; here it also covers the act and the second read.
python3 - "$SCRATCH" <<'PY' || fail "the audit log leaked page-derived content"
import json, os, sys
support = sys.argv[1]
path = os.path.join(support, "audit.jsonl")
assert os.path.exists(path), "no audit log was written"
raw = open(path, encoding="utf-8").read()
for forbidden in ("BROWSER-GATE-PAGE", "BROWSER-GATE-ACTED", "BROWSER-GATE-FILE-CONTENT", "127.0.0.1"):
    assert forbidden not in raw, f"the audit leaked {forbidden}"
assert '"argumentsDigest"' in raw, "the audit has no argument digest"
entries = [json.loads(line) for line in raw.splitlines() if line.strip()]
tools = {entry.get("tool") for entry in entries}
assert "get_page_text" in tools and "click" in tools, tools
print(f"   audit holds {len(entries)} digests and no page text or URL")
PY

# A CEF helper carries `--user-data-dir` under the scratch path, so a surviving helper is visible
# as a process naming it. Give the helpers a moment to exit with their parent.
for _ in $(seq 1 20); do
    pgrep -f "$SCRATCH" >/dev/null 2>&1 || break
    sleep 0.25
done
if pgrep -f "$SCRATCH" >/dev/null 2>&1; then
    pgrep -fl "$SCRATCH" >&2 || true
    fail "a process still names the scratch support directory"
fi
printf '   no app or CEF helper survived\n'

step "cleanup"
cleanup
trap - EXIT
[ ! -e "$SCRATCH" ] || fail "the scratch support directory was not removed"
[ ! -e "$FIXTURE" ] || fail "the fixture directory was not removed"

printf '\n\033[32mPASS\033[0m — read, act, verify, upload from the inbox, decline the native chooser, close, and no leaked tab, process or page text\n'
