#!/usr/bin/env bash
#
# The loop's memory of "before".
#
#   hillclimb/snapshot.sh init      # once, before the baseline capture
#   hillclimb/snapshot.sh changed   # files that differ from the snapshot
#   hillclimb/snapshot.sh revert    # restore the snapshot (the loop's revert)
#   hillclimb/snapshot.sh diff      # unified diff against the snapshot
#
# **Why a snapshot and not `git checkout`.** This worktree is deliberately not clean: the person's
# in-progress work is uncommitted across the whole repo, including every file in this surface. A
# `git checkout -- <file>` would discard *their* work, not the loop's. So the revert restores the
# exact bytes the loop started from, and touches nothing else. The ledger's "final diff" is therefore
# the snapshot diff, not `git diff`.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
REPO="$PWD"
SNAP="${CRAB_HILLCLIMB_SNAPSHOT:-/private/tmp/hillclimb-baseline}"

# `Sources` is the whole product; `Package.swift` is listed because a build change is a product
# change and the scope gate must see it. Another surface can bind its own trees:
#   CRAB_HILLCLIMB_TREES="rust/crab-app/src" hillclimb/snapshot.sh init
if [ -n "${CRAB_HILLCLIMB_TREES:-}" ]; then
    read -r -a TREES <<< "$CRAB_HILLCLIMB_TREES"
else
    TREES=(Sources Package.swift)
fi

case "${1:-}" in
    init)
        if [ -e "$SNAP" ]; then
            echo "snapshot already exists: $SNAP (delete it deliberately to re-baseline)" >&2
            exit 1
        fi
        mkdir -p "$SNAP"
        for tree in "${TREES[@]}"; do
            if [ -d "$tree" ]; then
                /usr/bin/rsync -a "$tree" "$SNAP/"
            elif [ -f "$tree" ]; then
                /usr/bin/rsync -a "$tree" "$SNAP/"
            fi
        done
        echo "snapshot written to $SNAP"
        ;;
    advance)
        # After a **keep**, the snapshot must move to the new best, or the next iteration's revert would
        # undo two changes instead of one. Called by the loop, never by hand mid-iteration.
        rm -rf "$SNAP"
        mkdir -p "$SNAP"
        for tree in "${TREES[@]}"; do
            [ -e "$tree" ] && /usr/bin/rsync -a "$tree" "$SNAP/"
        done
        echo "snapshot advanced to the current tree"
        ;;
    changed)
        for tree in "${TREES[@]}"; do
            if [ -d "$tree" ]; then
                { /usr/bin/diff -rq "$SNAP/$(basename "$tree")" "$tree" 2>/dev/null || true; } \
                    | sed -n 's/^Files .* and \(.*\) differ$/\1/p; s/^Only in \(.*\): \(.*\)$/\1\/\2/p'
            elif [ -f "$tree" ]; then
                cmp -s "$SNAP/$(basename "$tree")" "$tree" || echo "$tree"
            fi
        done | sort -u
        ;;
    revert)
        changed="$(hillclimb/snapshot.sh changed)"
        if [ -z "$changed" ]; then
            echo "nothing to revert"
            exit 0
        fi
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            rel="${path#"$SNAP"/}"
            if [ -e "$SNAP/$rel" ]; then
                mkdir -p "$(dirname "$rel")"
                /usr/bin/rsync -a "$SNAP/$rel" "$rel"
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
                /usr/bin/diff -ru "$SNAP/$(basename "$tree")" "$tree" || true
            elif [ -f "$tree" ]; then
                /usr/bin/diff -u "$SNAP/$(basename "$tree")" "$tree" || true
            fi
        done
        ;;
    *)
        echo "usage: hillclimb/snapshot.sh init|changed|revert|diff" >&2
        exit 2
        ;;
esac
