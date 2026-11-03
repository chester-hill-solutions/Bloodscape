#!/usr/bin/env bash
#
# The W1 gate's capacity acceptance check (E1, DEC-28 / WS-U1): with four idle harness clients
# holding every writer slot, a real `crab exec` succeeds WITHOUT `--reclaim`, `crab status`
# reports the honest state at each step, and the reserved one-shot slot is released when the
# call leaves — FIELD-NOTES-13 §4 recorded one-shot calls leaking their slots until
# `crab doctor --reclaim --all --yes` cleared them, and this smoke exists to make that shape
# impossible to reintroduce without failing a gate.
#
#   ./scripts/capacity-smoke.sh
#   CRAB_BUNDLE=dist/CrabScape-Run.app ./scripts/capacity-smoke.sh
#
# The bundle defaults to dist/CrabScape-Capacity.app, NOT dist/CrabScape.app: the default bundle
# is the one the user's live app runs from, and `bundle.sh` rm -rf's it on every rebuild, so a
# smoke that defaulted there would destroy a running installation's bundle. The one-shot CLI
# subprocesses use the real .build/debug/crab — the same binary `crab exec` runs in the field,
# which is the point: the name it sends at `initialize` is the thing the reserved slot decides on.
#
# Never touches the real support directory: the app gets a scratch CRAB_SUPPORT_DIR, and every
# holder is a raw socket pair this script closes in its cleanup. No CDP, no fixtures, no file://.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

APP="${CRAB_BUNDLE:-dist/CrabScape-Capacity.app}"
APP_BIN="$APP/Contents/MacOS/CrabApp"
CRAB=".build/debug/crab"

fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

[ -x "$APP_BIN" ] || fail "no app at $APP_BIN (run ./scripts/bundle.sh first)"
[ -x "$CRAB" ] || fail "no CLI at $CRAB (run swift build --product crab first)"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/crab-capacity.XXXXXX") || fail "could not make a scratch directory"
APP_PID=""
cleanup() {
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    rm -rf "$SCRATCH"
}
trap cleanup EXIT

step "launch"
export CRAB_SUPPORT_DIR="$SCRATCH"
"$APP_BIN" >"$SCRATCH/app.log" 2>&1 &
APP_PID=$!
for _ in $(seq 1 80); do
    [ -f "$SCRATCH/agent-surface.json" ] && [ -f "$SCRATCH/agent-status.json" ] && break
    sleep 0.25
done
[ -f "$SCRATCH/agent-surface.json" ] || fail "the app never published its discovery file"
printf '   app pid %s\n' "$APP_PID"

step "the reserved slot contract"
# One probe drives the whole contract, because the reserved holder has to stay connected across
# the `crab status` and second-`crab exec` checks — a holder this script spawns separately could
# not be timed against them.
python3 - "$SCRATCH" "$CRAB" <<'PY' || fail "the capacity probe failed"
import json, os, socket, subprocess, sys, time

support, crab = sys.argv[1], sys.argv[2]
discovery = json.load(open(os.path.join(support, "agent-surface.json")))
status_path = os.path.join(support, "agent-status.json")
sock_path = discovery["mcpSocketPath"]

def status():
    return json.load(open(status_path))

def wait_for(predicate, what, timeout=10.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        record = status()
        if predicate(record):
            return record
        time.sleep(0.05)
    raise SystemExit(f"timed out waiting for {what}")

def connect(name):
    """A raw writer-socket client shaped like the CLI verb that names itself `name`."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(sock_path)
    f = sock.makefile("rwb", buffering=0)
    f.write((json.dumps({
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                   "clientInfo": {"name": name, "version": "1"}},
    }) + "\n").encode())
    line = f.readline()
    if not line:
        raise SystemExit(f"{name}: the browser closed the connection before the handshake")
    return sock, f

def run_cli(*arguments):
    return subprocess.run(
        [crab, *arguments], capture_output=True, text=True,
        env={**os.environ, "CRAB_SUPPORT_DIR": support},
    )

# --- Four idle holders: every harness slot taken --------------------------------
holders = []
for index in range(4):
    sock, f = connect("crab repl")
    holders.append((sock, f))
wait_for(lambda record: len(record["stdio_clients"]) == 4, "the four holders to register")
print("   4 holders attached — every harness slot taken")

# --- 4/4 with the reserved slot free is healthy, not contended -------------------
record = wait_for(
    lambda r: r.get("stdio_reserved_capacity") == 1 and r.get("reserved_stdio_client") is None,
    "the record to publish the free reserved slot",
)
result = run_cli("status")
assert result.returncode == 0, result.stderr
assert "health:    healthy" in result.stdout, result.stdout
assert "clients:    4/4" in result.stdout, result.stdout
assert "may still connect" in result.stdout, result.stdout
assert "contended" not in result.stdout, result.stdout
print("   crab status -> healthy, clients: 4/4, a one-shot call may still connect")

# --- The contract: one crab exec beside four idle holders, no --reclaim -----------
result = run_cli("exec", "list_tabs")
assert result.returncode == 0, result.stderr
assert '"count"' in result.stdout, result.stdout
print("   crab exec list_tabs -> succeeded without --reclaim")

# --- And the slot is released when the call leaves (FIELD-NOTES-13 §4) ------------
wait_for(lambda r: r.get("reserved_stdio_client") is None, "the reserved slot to be released")
print("   reserved slot released after the call — no ghost entry")

# --- The reserved slot, named ------------------------------------------------------
sock, f = connect("crab exec")
wait_for(
    lambda r: (r.get("reserved_stdio_client") or {}).get("name") == "crab exec",
    "the reserved slot to be confirmed",
)
result = run_cli("status")
# Truly full is contended by definition — every slot, reserved included, is taken — and that
# is the one state allowed to say so.
assert result.returncode == 2, (result.returncode, result.stdout, result.stderr)
assert "clients:    4/4" in result.stdout, result.stdout
assert "reserved:  crab exec" in result.stdout, result.stdout
assert "contended" in result.stdout, result.stdout
print("   crab status -> names the reserved slot beside clients: 4/4, honestly contended")

# --- Truly full: a second one-shot is refused, and says why -----------------------
result = run_cli("exec", "list_tabs")
assert result.returncode == 2, (result.returncode, result.stderr)
assert "reserved one-shot slot is taken" in result.stderr, result.stderr
assert "Truly full" in result.stderr, result.stderr
print("   a second one-shot while the slot is held -> refused as truly full")

# --- The release path again: after the holder leaves, the next call fits -----------
# Closing the *socket* is not enough: `sock.makefile` holds a reference to the same descriptor, so
# `sock.close()` alone leaves the connection open and the server never sees EOF. (Verified: a peer
# gets `b''` only after the file object is closed.) That is a property of the harness, not of the
# browser — and it is exactly the shape that would have made a real leak look like a harness bug, or
# the reverse, so close both and say why.
f.close()
sock.close()
wait_for(lambda r: r.get("reserved_stdio_client") is None, "the reserved slot to be released again")
result = run_cli("exec", "list_tabs")
assert result.returncode == 0, result.stderr
assert '"count"' in result.stdout, result.stdout
print("   after the one-shot left, the next crab exec fits again")

for holder, _ in holders:
    holder.close()
PY

printf '\n\033[32mPASS\033[0m — crab exec fits beside four idle holders; the reserved slot is named, released, and refused only when truly full\n'
