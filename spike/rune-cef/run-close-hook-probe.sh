#!/usr/bin/env bash
set -euo pipefail

SPIKE_ROOT=$(cd "$(dirname "$0")" && pwd)
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
CACHE="$SPIKE_ROOT/.cache/native-close-hook-probe"
mkdir -p "$CACHE/clang-modules"
export CLANG_MODULE_CACHE_PATH="$CACHE/clang-modules"

xcrun --sdk macosx clang -isysroot "$SDKROOT" -fobjc-arc \
    -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" -framework AppKit \
    -I "$SPIKE_ROOT/cef-host/Sources/NativeAXBridge/include" \
    "$SPIKE_ROOT/cef-host/Sources/NativeAXBridge/NativeWindowLifecycle.m" \
    "$SPIKE_ROOT/native/close-hook-probe.m" \
    -o "$CACHE/native-close-hook-probe" 2> "$CACHE/build.log"

"$CACHE/native-close-hook-probe" > "$CACHE/result.json"
cat "$CACHE/result.json"
