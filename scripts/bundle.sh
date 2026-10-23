#!/usr/bin/env bash
#
# Build the .app, name it, and put the icon on it.
#
#   ./scripts/bundle.sh
#
# Two steps, and the order is the entire reason this script exists rather than a documented
# copy-paste of `swift package cef bundle`:
#
#   1. **bundle** — `swift package cef bundle` generates `dist/CrabApp.app`, writes its own
#      `Info.plist` (with no icon) and then **ad-hoc signs the result**.
#   2. **icon** — so the icon has to go on *after* bundling, and the bundle then has to be
#      **re-signed**, because editing the contents of a signed bundle invalidates its seal. Skip
#      the re-sign and macOS reports "CrabApp is damaged and can't be opened", which reads like a
#      corrupted download rather than a missing step.
#
# It also finishes the app's **name**. `cefapp.json` can only set `CFBundleDisplayName`; the bundle's
# own path and `CFBundleName` (what the app menu reads) follow the SwiftPM product name, and this
# script does not rename that product — the repository, the targets, the support directory and the
# `CRAB_*` environment variables all keep their original names deliberately. So the app is named
# CrabScape while everything around it is still `crab-browser`: one line is easier to read than a
# half-renamed codebase, and it keeps `pkill -f CrabApp` and the AppleScript process name valid.
#
# The icon is applied from out here because the CEF plugin offers no hook for it —
# `CefAppConfig` (read from `Sources/CrabApp/cefapp.json`) carries only bundleIdentifier,
# displayName, minimumSystemVersion and signingIdentity — and patching `.build/checkouts` is
# explicitly not allowed in this project: a local patch to a dependency is re-resolved away, so an
# icon wired in that way would silently disappear on the next `swift package resolve`.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

ICON_SOURCE="output/imagegen/crab-navigator.icns"
# What the bundler produces, and what we publish. The CEF bundler names the bundle after the
# **product** (`CrabApp`, which the SwiftPM target is called), and `cefapp.json` can only override
# `CFBundleDisplayName` — not `CFBundleName`, and not the bundle's own path. So the rest of the
# rename is finished here, where the plist is already being edited. The repository, the targets, the
# support directory and the `CRAB_*` variables deliberately keep their names: this renames the *app*.
BUILT="dist/CrabApp.app"
APP="dist/CrabScape.app"
ICON_NAME="crabscape"
APP_NAME="CrabScape"

fail() { printf '\033[31merror\033[0m: %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

# Fail loudly rather than building an icon-less app. A bundle step that quietly succeeds while
# producing a generic icon is how "we have an icon" and "the app shows an icon" drift apart.
[ -f "$ICON_SOURCE" ] || fail "no icon at $ICON_SOURCE (expected the .icns from the icon work)"

step "bundle"
swift package --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product CrabApp

[ -d "$BUILT" ] || fail "the bundler reported success but $BUILT does not exist"

step "name"
# Removed first, not moved over: `mv` onto an existing bundle nests the new one inside the old one's
# directory on some filesystems, which produces an app that launches but is a copy of a stale build.
rm -rf "$APP"
mv "$BUILT" "$APP"
printf '   %s -> %s\n' "$BUILT" "$APP"

step "icon + name in the plist"
RESOURCES="$APP/Contents/Resources"
mkdir -p "$RESOURCES"
cp "$ICON_SOURCE" "$RESOURCES/$ICON_NAME.icns"

# Replace rather than assume absent: a second run must not fail on a key the first one added.
set_plist() {
    /usr/libexec/PlistBuddy -c "Delete :$1" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$APP/Contents/Info.plist"
}
set_plist CFBundleIconFile "$ICON_NAME"
# `CFBundleName` is what the **app menu** reads, while `CFBundleDisplayName` (set by cefapp.json) is
# what the Dock and Finder read. Setting only one leaves the app called two different things in two
# places a person looks at the same time.
set_plist CFBundleName "$APP_NAME"
printf '   %s\n' "$RESOURCES/$ICON_NAME.icns"
printf '   CFBundleIconFile = %s, CFBundleName = %s\n' "$ICON_NAME" "$APP_NAME"

# Finder caches the icon per bundle path and mtime; without this an already-open Finder window
# keeps showing the old one and it looks like the step did nothing.
touch "$APP"

step "re-sign (the bundle changed, so the old seal is broken)"
if codesign --force --deep --sign - "$APP"; then
    printf '   ad-hoc signature applied\n'
else
    # Not fatal: an ad-hoc signed app still runs from this machine. But it is worth saying, because
    # the symptom (Gatekeeper refusing to open it) does not point back to this line.
    printf '\033[33m   warning\033[0m: re-signing failed; Gatekeeper may refuse to open the app\n' >&2
fi

step "verify"
# Assert rather than assume. "We have an icon" and "the app shows an icon" drift apart quietly,
# and the drift lasts until someone happens to look at a Dock.
/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$APP/Contents/Info.plist" >/dev/null 2>&1 \
    || fail "CFBundleIconFile is missing from the built Info.plist"
[ -f "$RESOURCES/$ICON_NAME.icns" ] || fail "$ICON_NAME.icns is not in Contents/Resources"
printf '   CFBundleIconFile set, .icns present\n'

# Both names are asserted, because the failure this catches is subtle: the Dock can say CrabScape
# while the app menu still says CrabApp, and each check looks correct on its own.
for key in CFBundleName CFBundleDisplayName; do
    value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist" 2>/dev/null || echo "")
    [ "$value" = "$APP_NAME" ] || fail "$key is '$value', expected '$APP_NAME'"
done
printf '   both names are %s\n' "$APP_NAME"

if codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    printf '   signature verifies\n'
else
    printf '\033[33m   warning\033[0m: the bundle signature does not verify\n' >&2
fi

printf '\n\033[32mReady\033[0m — open "%s"\n' "$APP"
printf '   note: the executable is still CrabApp (the SwiftPM target was not renamed), so\n'
printf '         `pkill -9 -f CrabApp` and AppleScript'"'"'s process name remain correct.\n'
