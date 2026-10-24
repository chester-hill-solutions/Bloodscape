#!/usr/bin/env bash
#
# Install the developer front: symlink `crab` and `crab-mcp` into a bin directory on PATH.
#
#   ./scripts/install-cli.sh
#   CRAB_BIN_DIR=~/bin ./scripts/install-cli.sh
#
# The two binaries are a pair. `crab mcp` writes an mcp.json fragment that points at the
# `crab-mcp` next to `crab`, and the CLI retries when the browser's one-client-at-a-time socket is
# busy. Symlinking both into the same directory keeps that relationship intact, which is what makes
# the printed config work without editing.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

BIN="${CRAB_BIN_DIR:-$HOME/.local/bin}"

step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

step "build"
swift build --product crab
swift build --product crab-mcp

step "link"
mkdir -p "$BIN"
ln -sf "$PWD/.build/debug/crab" "$BIN/crab"
ln -sf "$PWD/.build/debug/crab-mcp" "$BIN/crab-mcp"
printf '   %s/crab\n   %s/crab-mcp\n' "$BIN" "$BIN"

step "PATH"
case ":$PATH:" in
    *":$BIN:"*)
        printf '   %s is already on PATH\n' "$BIN"
        ;;
    *)
        printf '   Add it to your shell profile:\n\n'
        printf '     export PATH="%s:$PATH"\n\n' "$BIN"
        ;;
esac

printf '\033[32mReady\033[0m — run "crab help"\n'
