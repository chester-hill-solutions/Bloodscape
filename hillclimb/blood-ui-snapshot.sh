#!/usr/bin/env bash
#
# Byte snapshot of the Blood native UI surface for the hill-climb loop.
# Revert restores the exact bytes the loop started from; never uses git checkout.
#
#   hillclimb/blood-ui-snapshot.sh init|advance|changed|revert|diff
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SNAP="${BLOOD_UI_HILLCLIMB_SNAPSHOT:-/private/tmp/crab-blood-ui-hillclimb}"
read -r -a TREES <<< "${BLOOD_UI_HILLCLIMB_TREES:-blood/ui}"

snapshot_into() {
    for tree in "${TREES[@]}"; do
        if [ -d "$tree" ]; then
            mkdir -p "$SNAP/$tree"
            /usr/bin/rsync -a --exclude '.git' "$tree/" "$SNAP/$tree/"
        elif [ -f "$tree" ]; then
            mkdir -p "$SNAP/$(dirname "$tree")"
            /bin/cp -p "$tree" "$SNAP/$tree"
        else
            echo "warning: $tree does not exist; skipping" >&2
        fi
    done
}

changed_paths() {
    /usr/bin/python3 - "$ROOT" "$SNAP" "${TREES[@]}" <<'PY'
import os, sys
root, snap, *trees = sys.argv[1:]
out = []
for tree in trees:
    src_root = os.path.join(root, tree)
    snap_root = os.path.join(snap, tree)
    def collect(base):
        seen = set()
        if os.path.isfile(base):
            return {tree}
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = [d for d in dirnames if d != ".git"]
            for name in filenames:
                full = os.path.join(dirpath, name)
                seen.add(os.path.relpath(full, root))
        return seen
    src = collect(src_root) if os.path.exists(src_root) else set()
    old = collect(snap_root) if os.path.exists(snap_root) else set()
    for rel in sorted(src | old):
        a = os.path.join(snap, rel)
        b = os.path.join(root, rel)
        if not os.path.exists(a) or not os.path.exists(b):
            out.append(rel)
            continue
        with open(a, "rb") as fa, open(b, "rb") as fb:
            if fa.read() != fb.read():
                out.append(rel)
for rel in sorted(set(out)):
    print(rel)
PY
}

case "${1:-}" in
    init)
        if [ -e "$SNAP" ]; then
            echo "snapshot already exists: $SNAP (delete it deliberately to re-baseline)" >&2
            exit 1
        fi
        mkdir -p "$SNAP"
        snapshot_into
        echo "snapshot written to $SNAP"
        ;;
    advance)
        rm -rf "$SNAP"
        mkdir -p "$SNAP"
        snapshot_into
        echo "snapshot advanced to the current tree"
        ;;
    changed)
        changed_paths
        ;;
    revert)
        changed="$(changed_paths)"
        if [ -z "$changed" ]; then
            echo "nothing to revert"
            exit 0
        fi
        while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            if [ -e "$SNAP/$rel" ]; then
                mkdir -p "$(dirname "$rel")"
                /bin/cp -p "$SNAP/$rel" "$rel"
                echo "restored $rel"
            else
                rm -f "$rel"
                echo "removed $rel (added by the iteration)"
            fi
        done <<< "$changed"
        ;;
    diff)
        for tree in "${TREES[@]}"; do
            if [ -d "$tree" ]; then
                /usr/bin/diff -ru "$SNAP/$tree" "$tree" || true
            elif [ -f "$tree" ]; then
                /usr/bin/diff -u "$SNAP/$tree" "$tree" || true
            fi
        done
        ;;
    *)
        echo "usage: hillclimb/blood-ui-snapshot.sh init|advance|changed|revert|diff" >&2
        exit 2
        ;;
esac
