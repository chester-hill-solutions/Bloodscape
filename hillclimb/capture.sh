#!/usr/bin/env bash
#
# Capture every fixed state at every fixed viewport for one hill-climb run.
#
#   hillclimb/capture.sh baseline
#   hillclimb/capture.sh iter-3-after
#
# One label = one run directory under `hillclimb/runs/`. The script refuses to overwrite a label,
# because an A/B comparison whose "before" can be silently replaced is not a comparison.
#
# What it does, in order:
#   1. serves the frozen fixture on a fixed loopback port,
#   2. builds a **debug** QA bundle (the capture probe is `#if DEBUG`, like the other smoke probes),
#   3. launches it against a disposable support directory that cannot touch the real profile,
#   4. waits for the in-app probe to write `manifest.json` and quit itself,
#   5. validates the manifest (states x viewports, DPR 2, no probe failures),
#   6. copies the PNGs, manifest, log and a digest of the harness into the run directory.
#
# The port, viewports, state list and fixture are constants. They are part of the *ruler*: see
# `hillclimb/RUNBOOK.md` §5. Changing them mid-run invalidates every comparison before it.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
REPO="$PWD"

LABEL="${1:-}"
if [ -z "$LABEL" ]; then
    echo "usage: hillclimb/capture.sh <label>" >&2
    exit 2
fi
case "$LABEL" in
    *[!A-Za-z0-9._-]*) echo "label may only contain letters, digits, dot, dash, underscore" >&2; exit 2 ;;
esac

PORT=8731
VIEWPORTS="${CRAB_HILLCLIMB_VIEWPORTS:-900x650,1280x800,1600x1000}"
FIXTURE_DIR="$REPO/hillclimb/fixture"
RUN_DIR="$REPO/hillclimb/runs/$LABEL"
WORK="/private/tmp/hillclimb-work-$LABEL"
SUPPORT="$WORK/profile"
BUNDLE="$REPO/dist/CrabScape-HillClimb.app"
BINARY="$BUNDLE/Contents/MacOS/CrabApp"
LOG="$WORK/app.log"

[ ! -e "$RUN_DIR" ] || { echo "run '$LABEL' already exists: $RUN_DIR" >&2; exit 1; }
[ -x /usr/bin/python3 ] || { echo "python3 is required to serve the fixture" >&2; exit 1; }
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port $PORT is already in use; the fixture port is fixed for reproducibility" >&2
    exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK" "$SUPPORT" "$RUN_DIR"

SERVER_PID=""
APP_PID=""
cleanup() {
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
    [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
}
trap cleanup EXIT

echo "== fixture =="
/usr/bin/python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FIXTURE_DIR" >"$WORK/fixture.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
    curl -sf "http://127.0.0.1:$PORT/index.html" >/dev/null 2>&1 && break
    sleep 0.1
done
curl -sf "http://127.0.0.1:$PORT/index.html" >/dev/null || { echo "fixture server did not start" >&2; cat "$WORK/fixture.log" >&2; exit 1; }
echo "   http://127.0.0.1:$PORT/index.html"

echo "== bundle (debug) =="
CRAB_CONFIGURATION=debug CRAB_BUNDLE_PATH="dist/CrabScape-HillClimb.app" ./scripts/bundle.sh >"$WORK/bundle.log" 2>&1 || {
    echo "bundle failed; tail:" >&2; tail -25 "$WORK/bundle.log" >&2; exit 1
}

echo "== capture =="
CRAB_SUPPORT_DIR="$SUPPORT" \
CRAB_HILLCLIMB_OUT="$WORK/out" \
CRAB_HILLCLIMB_FIXTURE="http://127.0.0.1:$PORT/index.html" \
CRAB_HILLCLIMB_VIEWPORTS="$VIEWPORTS" \
    "$BINARY" >"$LOG" 2>&1 &
APP_PID=$!

DEADLINE=$((SECONDS + 300))
while [ ! -f "$WORK/out/manifest.json" ]; do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        echo "the app exited before writing a manifest; last 40 log lines:" >&2
        tail -40 "$LOG" >&2
        exit 1
    fi
    if [ "$SECONDS" -ge "$DEADLINE" ]; then
        echo "timed out waiting for the capture probe; last 40 log lines:" >&2
        tail -40 "$LOG" >&2
        exit 1
    fi
    sleep 0.5
done

# The probe terminates itself; give it a beat, then insist.
for _ in $(seq 1 40); do kill -0 "$APP_PID" 2>/dev/null || break; sleep 0.25; done
kill "$APP_PID" 2>/dev/null || true
wait "$APP_PID" 2>/dev/null || true
APP_PID=""

echo "== validate =="
VALIDATION=$(/usr/bin/python3 - "$WORK/out" "$VIEWPORTS" <<'PY'
import hashlib, json, os, sys
out, viewports = sys.argv[1], sys.argv[2].split(",")
m = json.load(open(os.path.join(out, "manifest.json")))
problems = []
expected = len(m["states"]) * len(viewports)
if m["failures"]:
    problems += ["probe failures: " + "; ".join(m["failures"])]
if len(m["captures"]) != expected:
    problems.append(f"expected {expected} captures, manifest has {len(m['captures'])}")
if sorted(m["viewports"]) != sorted(viewports):
    problems.append(f"viewports drifted: {m['viewports']} != {viewports}")
seen = set()
for c in m["captures"]:
    seen.add((c["state"], c["viewport"]))
    if c.get("isKeyWindow") is not True:
        problems.append(c["path"] + " is not a key-window capture")
    if c["state"] == "chat-empty" and c.get("draftUTF8Count") != 0:
        problems.append(c["path"] + " has a nonempty draft in the empty fixture")
    p = os.path.join(out, c["path"])
    if not os.path.exists(p):
        problems.append("missing file " + c["path"]); continue
    if os.path.getsize(p) < 20000:
        problems.append(f"{c['path']} is only {os.path.getsize(p)} bytes (blank capture?)")
    w, h = c["pixelSize"]
    pw, ph = c["pointSize"]
    if abs(c["dpr"] - 2) > 0.01:
        problems.append(f"{c['path']} captured at {c['dpr']:.3f}x, expected 2x")
    if abs(w - 2 * pw) > 2 or abs(h - 2 * ph) > 2:
        problems.append(f"{c['path']} pixel {w}x{h} does not match 2x point {pw}x{ph}")
for s in m["states"]:
    for v in viewports:
        if (s["name"], v) not in seen:
            problems.append(f"missing capture {s['name']}@{v}")
print(json.dumps({"ok": not problems, "problems": problems,
                  "captures": len(m["captures"])}))
PY
)
echo "   $VALIDATION"
if ! echo "$VALIDATION" | grep -q '"ok": true'; then
    echo "capture validation failed" >&2
    cp "$LOG" "$RUN_DIR/app.log" 2>/dev/null || true
    exit 1
fi

echo "== publish =="
cp "$WORK/out"/*.png "$RUN_DIR/"
cp "$WORK/out/manifest.json" "$RUN_DIR/"
cp "$LOG" "$RUN_DIR/app.log"
cp "$WORK/bundle.log" "$RUN_DIR/bundle.log"

/usr/bin/python3 - "$REPO" "$RUN_DIR" "$LABEL" "$VIEWPORTS" <<'PY'
import hashlib, json, os, subprocess, sys, time
repo, run_dir, label, viewports = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()
def git(*args):
    return subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True).stdout.strip()
harness = [
    "Sources/CrabApp/HillClimbCapture.swift",
    "hillclimb/capture.sh",
    "hillclimb/workspace-actions-rubric.md",
    "hillclimb/workspace-actions-critic.md",
    "hillclimb/fixture/index.html",
    "hillclimb/fixture/notes.html",
]
meta = {
    "label": label,
    "capturedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "commit": git("rev-parse", "HEAD"),
    "worktreeDirty": bool(git("status", "--porcelain")),
    "dirtyPaths": [line[3:] for line in git("status", "--porcelain").splitlines()][:40],
    "viewports": viewports.split(","),
    "harness": {p: sha(os.path.join(repo, p)) for p in harness if os.path.exists(os.path.join(repo, p))},
    "artifacts": {name: sha(os.path.join(run_dir, name))
                  for name in sorted(os.listdir(run_dir)) if name.endswith(".png")},
}
json.dump(meta, open(os.path.join(run_dir, "run.json"), "w"), indent=2, sort_keys=True)
print(f"   {len(meta['artifacts'])} PNGs published to hillclimb/runs/{label}")
PY

rm -rf "$WORK"
echo "== done =="
echo "   hillclimb/runs/$LABEL"
