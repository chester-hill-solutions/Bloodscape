#!/bin/sh
set -eu

CRAB_CEF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$CRAB_CEF_DIR/../.." && pwd)
CEF_ROOT=${CRAB_CEF150_ROOT:-"$REPO_ROOT/spike/rune-cef/.cache/cef150-evaluation/extracted/cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_macosarm64_minimal"}
BINDGEN=${CRAB_BINDGEN:-"$REPO_ROOT/spike/rune-cef/.cache/bindgen-tools/bin/bindgen"}
RUST_TOOLCHAIN_BIN=${CRAB_RUST_TOOLCHAIN_BIN:-"$REPO_ROOT/spike/rune-cef/.cache/rustup/toolchains/1.99.1-aarch64-apple-darwin/bin"}
SDK=$(xcrun --sdk macosx --show-sdk-path)
PATH="$RUST_TOOLCHAIN_BIN:$PATH"
export PATH

test -x "$BINDGEN"
test -x "$RUST_TOOLCHAIN_BIN/rustfmt"
test -f "$CEF_ROOT/include/capi/cef_app_capi.h"

"$BINDGEN" "$CRAB_CEF_DIR/src/cef150_wrapper.h" \
  --output "$CRAB_CEF_DIR/src/cef150.rs" \
  --allowlist-function 'cef_(execute_process|initialize|shutdown|do_message_loop_work|browser_host_create_browser_sync|request_context_create_context|string_userfree_utf16_free)' \
  --allowlist-type 'cef_(main_args|settings|request_context_settings|request_context_handler|request_context|app|browser_process_handler|client|display_handler|life_span_handler|load_handler|browser|browser_host|frame|window_info|browser_settings|base_ref_counted|string|rect)_t' \
  --allowlist-var 'CRAB_CEF_BINDINGS_API_VERSION' \
  --no-doc-comments \
  --formatter rustfmt \
  --use-core \
  --ctypes-prefix=core::ffi \
  --with-derive-default \
  --raw-line '#![allow(non_camel_case_types, non_snake_case, non_upper_case_globals, dead_code)]' \
  -- \
  -target arm64-apple-macosx15.0 \
  -DCEF_API_VERSION=14800 \
  -isysroot "$SDK" \
  -I"$CEF_ROOT"

# bindgen inserts --raw-line after running its formatter, so format once more
# to keep the generated module-level lint attribute aligned with workspace fmt.
"$RUST_TOOLCHAIN_BIN/rustfmt" --edition 2021 "$CRAB_CEF_DIR/src/cef150.rs"
