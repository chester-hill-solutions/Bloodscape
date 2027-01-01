#!/bin/bash
# Native regressions exercise production adapters in standalone executables.
set -euo pipefail
crab="${1:-}"
review=false
if [[ "$crab" == --review ]]; then review=true; crab=""; fi
if [[ -n "$crab" && "$crab" != /* ]]; then crab="$PWD/$crab"; fi
cd "$(dirname "$0")"
ulimit -c 0
base="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
if [[ -d "$base/opencode" ]]; then base="$base/opencode"; fi
scratch="$(mktemp -d "$base/bloodscape.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/home" "$scratch/profile" "$scratch/windows"
export MACOSX_DEPLOYMENT_TARGET=15.0
if ! $review && [[ -z "$crab" ]]; then
    crab="$scratch/crab"
    (cd ..; blood build crab.app.main -o "$crab")
fi
(cd ..; blood build crab.app.fixture.main -o "$scratch/fixture")
cc=(xcrun clang -fobjc-arc -Wall -Wextra -Werror -framework AppKit -framework WebKit -framework Security)
kit=native-kit/runtime

# Launch, recovery, attachments and page callbacks must never force activation.
if grep -nE 'activateIgnoringOtherApps|activateWithOptions:|activateFromApplication:|\[NSApp activate|requestUserAttention:|orderFrontRegardless|runModal|NSBeep' \
    ui/native/*.[hm] "$kit"/native/*.[hm]; then
    echo "Use passive feedback or a window-owned sheet. Never activate, beep or run an app-wide modal loop." >&2
    exit 1
fi

if ! $review; then
    "${cc[@]}" "$kit/tests/secrets.m" -o "$scratch/secrets"
    "${cc[@]}" "$kit/tests/permissions.m" "$kit/native/files.m" -o "$scratch/permissions"
fi
(cd ..; "${cc[@]}" -Wno-deprecated-declarations blood/ui/tests/workspace.m blood/"$kit"/native/*.m \
    -framework LocalAuthentication -framework AuthenticationServices -framework AVFoundation \
    -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreGraphics \
    -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers -framework PDFKit -lz -o "$scratch/workspace")
export CRAB_TEST_MARK="$PWD/../output/imagegen/Crab.iconset/icon_256x256.png"

export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home"
if $review; then
    cd "$scratch"
    ./fixture > hooks.json
    ./workspace profile --review
    exit
fi
# Exercise the local bundle from SIGN-IN.md in the disposable test home.
app="$scratch/CrabScape.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp ui/Info.plist "$app/Info.plist"
test "$(plutil -extract CFBundlePackageType raw "$app/Info.plist")" = APPL
test "$(plutil -extract CFBundleExecutable raw "$app/Info.plist")" = crab
cp "$crab" "$app/MacOS/crab"
crab="$app/MacOS/crab"
xcrun lipo "$crab" -verify_arch arm64
xcrun otool -L "$crab" > "$scratch/linked"
grep -Fq '/System/Library/Frameworks/WebKit.framework/' "$scratch/linked"
if grep -Ei 'Chromium Embedded Framework|libcef\.' "$scratch/linked"; then
    echo "Unexpected CEF dependency in the Blood application." >&2
    exit 1
fi
icon="$(plutil -extract CFBundleIconFile raw "$app/Info.plist")"
test "$icon" = crab-navigator.icns
iconutil -c icns ../output/imagegen/Crab.iconset -o "$app/Resources/$icon"
iconutil -c iconset "$app/Resources/$icon" -o "$scratch/check.iconset"
export CRAB_TEST_ICONSET=1
for source in ../output/imagegen/Crab.iconset/*.png; do
    test -s "$scratch/check.iconset/${source##*/}"
done
cd "$scratch"
./fixture > hooks.json
./fixture scene > scene.json
./workspace windows --checkpoint
TMPDIR="$scratch" ./fixture recover < windows/ui-patch.json > recovered.json
./workspace windows --recovered
"$scratch/secrets"
"$scratch/permissions" "$scratch/profile"
"$scratch/workspace" profile "$crab"
"$scratch/workspace" profile --relaunch
