#!/usr/bin/env bash
# Isolated, disposable feasibility test. No product/profile changes.
set -euo pipefail
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    export SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
fi
SPIKE_ROOT=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SPIKE_ROOT/../.." && pwd)
CACHE="$SPIKE_ROOT/.cache"
RUNE_REV=cfd4340f700f4534bfd56af4923cde925a512682
export CARGO_HOME="$CACHE/cargo"
export RUSTUP_HOME="$CACHE/rustup"
export CARGO_TARGET_DIR="$SPIKE_ROOT/target"
export CARGO_BUILD_JOBS=2

preflight() {
    python3 - "$SPIKE_ROOT" "${1:-10737418240}" <<'PY'
import json, shutil, sys
free = shutil.disk_usage(sys.argv[1]).free
required = int(sys.argv[2])
print(json.dumps({'free_bytes':free,'required_bytes':required,'build_can_start':free >= required}))
if free < required:
    print(f'Build blocked: need {required / 1024**3:g} GiB free for this stage.', file=sys.stderr)
    sys.exit(2)
PY
}

bootstrap() {
    mkdir -p "$CACHE"
    xcrun clang -isysroot "$SDKROOT" -fobjc-arc -framework AppKit \
        -I "$REPO_ROOT/Vendor/CefSwift/Sources/CCefAppKit/include" \
        "$REPO_ROOT/Vendor/CefSwift/Sources/CCefAppKit/CEFApplication.m" \
        "$SPIKE_ROOT/native/bootstrap.m" "$SPIKE_ROOT/native/probe.m" \
        -o "$CACHE/native-bootstrap-probe"
    "$CACHE/native-bootstrap-probe"
}

apply_cef_patches() {
    local patch_file="$SPIKE_ROOT/patches/cef-auth-io-thread.patch"
    if git -C "$REPO_ROOT" apply --reverse --check "$patch_file" >/dev/null 2>&1; then
        return
    fi
    git -C "$REPO_ROOT" apply --check "$patch_file"
    git -C "$REPO_ROOT" apply "$patch_file"
}

prepare() {
    if [ ! -x "$RUSTUP_HOME/toolchains/1.99.1-aarch64-apple-darwin/bin/rustc" ] || [ ! -d "$CACHE/rune/.git" ]; then
        preflight
    else
        preflight 2147483648
    fi
    mkdir -p "$CACHE"
    if [ ! -d "$CACHE/rune/.git" ]; then
        git clone --filter=blob:none --no-checkout https://github.com/anomalyco/rune.git "$CACHE/rune"
    fi
    git -C "$CACHE/rune" checkout --detach "$RUNE_REV"
    [ "$(git -C "$CACHE/rune" rev-parse HEAD)" = "$RUNE_REV" ]
    if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
        curl --fail --location --proto '=https' --tlsv1.2 \
            https://static.rust-lang.org/rustup/dist/aarch64-apple-darwin/rustup-init \
            --output "$CACHE/rustup-init"
        chmod +x "$CACHE/rustup-init"
        "$CACHE/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none
    fi
    if [ ! -x "$RUSTUP_HOME/toolchains/1.99.1-aarch64-apple-darwin/bin/rustc" ]; then
        "$CARGO_HOME/bin/rustup" toolchain install 1.99.1 --profile minimal
    fi
}

bundle() {
    python3 - "$SPIKE_ROOT" "$REPO_ROOT" "${1:-bootstrap}" <<'PY'
import os, pathlib, plistlib, shutil, sys
root, repo, mode = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
app = root/'.cache/CrabRuneProbe.app'
macos = app/'Contents/MacOS'
macos.mkdir(parents=True, exist_ok=True)
support = root/'.cache/support'
support.mkdir(exist_ok=True)
source_bundle = app if (app/'Contents/Frameworks/Chromium Embedded Framework.framework').exists() else repo/'dist/CrabScape.app'
environment = {'CRAB_RUNE_LOG': str(root/f'.cache/{mode}-window.log')}
if mode == 'cef':
    framework = source_bundle/'Contents/Frameworks/Chromium Embedded Framework.framework'
    with (source_bundle/'Contents/Info.plist').open('rb') as f:
        executable = plistlib.load(f)['CFBundleExecutable']
    helper_name = executable + ' Helper'
    helper = source_bundle/f'Contents/Frameworks/{helper_name}.app/Contents/MacOS/{helper_name}'
    if not framework.exists() or not helper.exists():
        raise SystemExit('Existing CEF bundle not found; set up dist/CrabScape.app first')
    environment.update(CRAB_RUNE_CEF_FRAMEWORK=str(framework), CRAB_RUNE_CEF_HELPER=str(helper),
                       CRAB_RUNE_SUPPORT=str(support), CRAB_RUNE_FIXTURE=str(root/'fixture.html'),
                       CRAB_RUNE_PROVENANCE=str(root/'.cache/build-provenance.json'),
                       CRAB_RUNE_AX_BRIDGE=os.environ.get('CRAB_RUNE_AX_BRIDGE', '1'),
                       CRAB_RUNE_PANES=os.environ.get('CRAB_RUNE_PANES', '2'),
                       CRAB_RUNE_TABS=os.environ.get('CRAB_RUNE_TABS', '0'),
                       CRAB_RUNE_WINDOWS=os.environ.get('CRAB_RUNE_WINDOWS', '0'))
shutil.copy2(root/'target/debug/crab-rune-bootstrap-spike', macos/'CrabRuneProbe')
info = {'CFBundleIdentifier':'com.chesterhillsolutions.rune-cef-spike',
        'CFBundleExecutable':'CrabRuneProbe','CFBundleName':'Crab Rune Probe',
        'CFBundlePackageType':'APPL','CFBundleVersion':'1',
        'NSHighResolutionCapable':True,'LSMinimumSystemVersion':'14.0',
        'LSEnvironment':environment}
with (app/'Contents/Info.plist').open('wb') as f: plistlib.dump(info,f)
print(app)
PY
    codesign --force --sign - "$CACHE/CrabRuneProbe.app"
}

case "${1:-bootstrap}" in
    preflight) preflight ;;
    bootstrap) bootstrap ;;
    prepare) prepare ;;
    package-cef)
        bundle cef
        python3 "$SPIKE_ROOT/capture_provenance.py" \
            --app "$CACHE/CrabRuneProbe.app" \
            --library "$SPIKE_ROOT/cef-host/.build/debug/libCrabRuneCEF.dylib" \
            --output "$CACHE/build-provenance.json" \
            --repackage
        ;;
    build)
        prepare
        cd "$SPIKE_ROOT"
        "$CARGO_HOME/bin/cargo" +1.99.1 build
        bundle bootstrap
        ;;
    build-cef)
        prepare
        apply_cef_patches
        export CLANG_MODULE_CACHE_PATH="$CACHE/clang-modules"
        export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE/swift-modules"
        swift build --disable-sandbox --package-path "$SPIKE_ROOT/cef-host" -j 2
        cd "$SPIKE_ROOT"
        "$CARGO_HOME/bin/cargo" +1.99.1 build --features cef
        if [ ! -d "$CACHE/CrabRuneProbe.app/Contents/Frameworks/Chromium Embedded Framework.framework" ]; then
            # Reuse the verified-download cache without changing the product build.
            mkdir -p "$SPIKE_ROOT/cef-host/.cef/downloads"
            python3 - "$REPO_ROOT/.cef/downloads" "$SPIKE_ROOT/cef-host/.cef/downloads" <<'PY'
import os, pathlib, sys
for archive in pathlib.Path(sys.argv[1]).glob('*.tar.bz2'):
    destination = pathlib.Path(sys.argv[2])/archive.name
    if not destination.exists(): os.link(archive,destination)
PY
            swift package --package-path "$SPIKE_ROOT/cef-host" \
                --allow-writing-to-package-directory --allow-network-connections all \
                cef bundle --product CrabRuneProbe --name CrabRuneProbe \
                --bundle-id com.chesterhillsolutions.rune-cef-spike --sign - \
                --manifest "$REPO_ROOT/Vendor/CefSwift/CEF_VERSION.json" --output "$SPIKE_ROOT/cef-host/.cache" \
                --_test-exe "$CARGO_TARGET_DIR/debug/crab-rune-bootstrap-spike" \
                --_test-helper-exe "$SPIKE_ROOT/cef-host/.build/debug/rune-cef-helper"
            python3 - "$SPIKE_ROOT" <<'PY'
import pathlib, shutil, sys
root = pathlib.Path(sys.argv[1])
destination = root/'.cache/CrabRuneProbe.app'
if destination.exists(): shutil.rmtree(destination)  # Only this spike's generated app.
shutil.move(root/'cef-host/.cache/CrabRuneProbe.app', destination)
PY
        fi
        bundle cef
        python3 "$SPIKE_ROOT/capture_provenance.py" \
            --app "$CACHE/CrabRuneProbe.app" \
            --library "$SPIKE_ROOT/cef-host/.build/debug/libCrabRuneCEF.dylib" \
            --output "$CACHE/build-provenance.json"
        ;;
    rune)
        prepare
        cd "$SPIKE_ROOT"
        "$CARGO_HOME/bin/cargo" +1.99.1 run
        ;;
    cef)
        python3 - "$CACHE/CrabRuneProbe.app" <<'PY'
import os, pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
with (app/'Contents/Info.plist').open('rb') as f: info = plistlib.load(f)
environment = dict(os.environ, **info.get('LSEnvironment', {}))
if 'CRAB_RUNE_CEF_HELPER' not in environment:
    raise SystemExit('Run bash spike/rune-cef/run.sh build-cef first')
exe = str(app/'Contents/MacOS'/info['CFBundleExecutable'])
os.execve(exe,[exe],environment)
PY
        ;;
    verify) python3 "$SPIKE_ROOT/verify.py" ;;
    *) printf 'Usage: bash spike/rune-cef/run.sh [preflight|bootstrap|prepare|build|build-cef|package-cef|rune|cef|verify]\n' >&2; exit 64 ;;
esac
