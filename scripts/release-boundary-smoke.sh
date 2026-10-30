#!/usr/bin/env bash
#
# WS-F F2/F3/F4 on a bundle, without a notarized artifact.
#
# Runs the decision-independent release-boundary checks against whatever bundle is given:
#   - tier-2 and CDP are off by default;
#   - the agent cannot read a personal-profile tab;
#   - a file: navigation is denied without confirmation;
#   - the audit holds digests, not the page text or URL;
#   - the HTTP listener is loopback-only, and tokenless/bad-token requests are refused;
#   - the bearer token is never written to discovery, status or the audit log.
#
#   ./scripts/release-boundary-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-1.0-candidate.app ./scripts/release-boundary-smoke.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"
CRAB="$APP/Contents/MacOS/crab"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"
[ -x "$CRAB" ] || fail "no crab at $CRAB"

step "distribution signing"
# A distribution bundle turns CEF's renderer sandbox on. The sandbox library is loaded **inside
# the helper**, and macOS refuses to map it when the helper and the library have different Team
# IDs: measured as `sandbox initialization failed ... different Team IDs`, followed by GPU/network
# process churn. `codesign` on the framework bundle does not descend into `Libraries/`, so this is
# the check that proves the release script's inside-out signing actually covered it.
if /usr/libexec/PlistBuddy -c 'Print :CrabDistribution' "$APP/Contents/Info.plist" 2>/dev/null | grep -q true; then
    sandbox_library="$APP/Contents/Frameworks/Chromium Embedded Framework.framework/Versions/A/Libraries/libcef_sandbox.dylib"
    [ -f "$sandbox_library" ] || fail "the distribution bundle has no CEF sandbox library at $sandbox_library"
    app_team=$(codesign -dv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2; exit}')
    library_team=$(codesign -dv "$sandbox_library" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2; exit}')
    [ -n "$app_team" ] || fail "the distribution app is not signed with a team; the sandbox cannot be verified"
    [ "$app_team" = "$library_team" ] \
        || fail "the CEF sandbox library is signed by '${library_team:-none}', not the app's '$app_team'; the renderer sandbox refuses to initialize with different Team IDs"
    printf '   CEF sandbox library and app share team %s\n' "$app_team"
else
    printf '   development bundle (CrabDistribution unset); sandbox signing check skipped\n'
fi

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-boundary.XXXXXX") || fail "could not make a scratch directory"
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/crab-boundary-fixture.XXXXXX") || fail "could not make a fixture directory"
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
<!doctype html><html><head><meta charset="utf-8"><title>Boundary fixture</title></head>
<body><p>BOUNDARY-SECRET-PAGE-TEXT</p></body></html>
HTML

step "launch with defaults"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE" >"$SCRATCH/server.log" 2>&1 &
SERVER_PID=$!
export CRAB_SUPPORT_DIR="$SCRATCH"
unset CRAB_CDP CRAB_AGENT_HTTP CRAB_AGENT_HTTP_TOKEN || true
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
printf '   app pid %s, fixture port %s\n' "$APP_PID" "$PORT"

python3 - "$SCRATCH" <<'PY' || fail "the default posture is not closed"
import json, os, sys
support = sys.argv[1]
discovery = json.load(open(os.path.join(support, "agent-surface.json")))
assert discovery["cdpPort"] == 0, discovery
assert discovery["cdpAddress"] == "", discovery
assert discovery["agentHTTPPort"] == 0, discovery
assert discovery["agentHTTPListening"] is False, discovery
assert not os.path.exists(os.path.join(support, "DevToolsActivePort")), "CDP wrote DevToolsActivePort while off"
status = json.load(open(os.path.join(support, "agent-status.json")))
assert status["cdp"]["enabled"] is False, status["cdp"]
assert status["http"]["listening"] is False, status["http"]
print("   CDP off, tier-2 off, no DevToolsActivePort")
PY

step "agent boundary and audit"
python3 - "$SCRATCH" "$PORT" <<'PY' || fail "an agent boundary check failed"
import json, os, socket, sys, time
support, port = sys.argv[1], sys.argv[2]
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
            raise SystemExit("socket closed")
        obj = json.loads(line)
        if obj.get("id") != next_id:
            continue
        if "error" in obj:
            raise SystemExit(obj["error"])
        return obj["result"]

def call(name, **arguments):
    result = request("tools/call", {"name": name, "arguments": {k: str(v) for k, v in arguments.items()}})
    text = result["content"][0]["text"]
    if result.get("isError"):
        return {"__error__": text}
    envelope = json.loads(text)
    return json.loads(envelope["data"]) if "data" in envelope else envelope

request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "boundary-smoke", "version": "1"}})
f.write((json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n").encode())

opened = call("open_tab", url=f"http://127.0.0.1:{port}/index.html")
tab = opened["tab_id"]
time.sleep(2.5)
page = call("get_page_text", tab_id=tab, limit=500)
assert "BOUNDARY-SECRET-PAGE-TEXT" in page.get("text", ""), page
print("   agent read its own tab")

file_nav = call("navigate", tab_id=tab, url="file:///etc/passwd")
assert "__error__" in file_nav, file_nav
message = file_nav["__error__"].lower()
assert "file" in message or "permission" in message or "denied" in message, message
print("   file: navigation refused without confirmation")

workspace = json.load(open(os.path.join(support, "workspace.json")))["document"]
agent_profiles = {p["id"]["rawValue"] for p in workspace["profiles"] if p.get("isAgentProfile")}
personal = None
for window in workspace["windows"]:
    for space in window["spaces"]:
        if space["profileID"]["rawValue"] in agent_profiles:
            continue
        for tier in ("topApps", "pinned", "unpinned"):
            for item in space.get(tier, []):
                if item.get("content", {}).get("kind") == "tab":
                    personal = item["id"]["rawValue"]
                    break
            if personal:
                break
        if personal:
            break
    if personal:
        break
assert personal, "no personal-profile tab in the workspace"
foreign = call("get_page_text", tab_id=personal, limit=200)
assert "__error__" in foreign, foreign
assert "profile" in foreign["__error__"].lower() or "not" in foreign["__error__"].lower(), foreign
print("   personal-profile tab refused to the agent session")
f.close(); s.close()
PY

python3 - "$SCRATCH" <<'PY' || fail "the audit log contains page-derived content"
import json, os, sys
support = sys.argv[1]
path = os.path.join(support, "audit.jsonl")
assert os.path.exists(path), "no audit log was written"
raw = open(path, encoding="utf-8").read()
for forbidden in ("BOUNDARY-SECRET-PAGE-TEXT", "127.0.0.1"):
    assert forbidden not in raw, f"the audit leaked {forbidden}"
assert '"argumentsDigest"' in raw, "the audit has no argument digest"
entries = [json.loads(line) for line in raw.splitlines() if line.strip()]
assert any(entry.get("tool") == "get_page_text" for entry in entries), entries
print(f"   audit holds {len(entries)} digests and no page text or URL")
PY

kill "$APP_PID" 2>/dev/null || true
wait "$APP_PID" 2>/dev/null || true
APP_PID=""

step "HTTP listener: loopback, token required, token never persisted"
TOKEN=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
export CRAB_AGENT_HTTP=1
export CRAB_AGENT_HTTP_TOKEN="$TOKEN"
"$APP_BIN" >"$SCRATCH/app-http.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    READY=$(python3 - "$SCRATCH" <<'PY'
import json, sys
d = json.load(open(sys.argv[1] + "/agent-surface.json"))
print(1 if d.get("agentHTTPListening") and d.get("agentHTTPPort") else 0)
PY
)
    [ "$READY" = "1" ] && break
    sleep 0.25
done

python3 - "$SCRATCH" "$TOKEN" <<'PY' || fail "the HTTP boundary check failed"
import json, os, subprocess, sys, urllib.error, urllib.request
support, token = sys.argv[1], sys.argv[2]
discovery = json.load(open(os.path.join(support, "agent-surface.json")))
assert discovery["agentHTTPListening"] is True, discovery
assert discovery["agentHTTPAddress"] == "127.0.0.1", discovery
port = discovery["agentHTTPPort"]
assert port > 0, discovery

# The kernel's listener address, not the app's claim: a wildcard bind would show *:port.
try:
    out = subprocess.run(
        ["lsof", "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-F", "n"],
        capture_output=True, text=True, timeout=5
    ).stdout
    names = [line[1:] for line in out.splitlines() if line.startswith("n")]
    assert names, "lsof saw no listener"
    assert all(name.startswith("127.0.0.1:") or name.startswith("[::1]:") for name in names), names
    print(f"   kernel listener is loopback-only: {', '.join(names)}")
except FileNotFoundError:
    print("   lsof unavailable; the discovery address still names loopback")

base = f"http://127.0.0.1:{port}/mcp"
body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                   "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                              "clientInfo": {"name": "boundary-http", "version": "1"}}}).encode()

def status(authorization=None):
    request = urllib.request.Request(base, data=body, method="POST")
    request.add_header("Content-Type", "application/json")
    if authorization is not None:
        request.add_header("Authorization", authorization)
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code

assert status() == 401, "a tokenless request was not refused"
assert status("Bearer " + "0" * 64) == 401, "a bad token was not refused"
assert status("Bearer " + token) == 200, "the correct token was refused"
print("   tokenless and bad-token requests 401; the correct token succeeds")

for name in ("agent-surface.json", "agent-status.json", "audit.jsonl"):
    path = os.path.join(support, name)
    if os.path.exists(path):
        assert token not in open(path, encoding="utf-8", errors="replace").read(), f"token written to {name}"
print("   the bearer token is absent from discovery, status and audit")
PY

printf '\n\033[32mPASS\033[0m — default posture, agent boundary, audit and HTTP auth verified on the bundle\n'
