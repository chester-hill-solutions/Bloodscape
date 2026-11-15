#!/usr/bin/env bash
#
# Build the .app, name it, and put the icon on it.
#
#   ./scripts/bundle.sh
#   CRAB_BUNDLE_PATH=dist/CrabScape-Preview.app ./scripts/bundle.sh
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
APP="${CRAB_BUNDLE_PATH:-dist/CrabScape.app}"
ICON_NAME="crabscape"
APP_NAME="CrabScape"
CONFIGURATION="${CRAB_CONFIGURATION:-release}"

fail() { printf '\033[31merror\033[0m: %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

# Fail loudly rather than building an icon-less app. A bundle step that quietly succeeds while
# producing a generic icon is how "we have an icon" and "the app shows an icon" drift apart.
[ -f "$ICON_SOURCE" ] || fail "no icon at $ICON_SOURCE (expected the .icns from the icon work)"
case "$CONFIGURATION" in debug|release) ;; *) fail "CRAB_CONFIGURATION must be debug or release" ;; esac
case "$APP" in dist/*.app) ;; *) fail "CRAB_BUNDLE_PATH must be an app directly under dist/" ;; esac
[ "$(dirname "$APP")" = "dist" ] || fail "CRAB_BUNDLE_PATH must be an app directly under dist/"
[ "$APP" != "$BUILT" ] || fail "CRAB_BUNDLE_PATH must differ from the intermediate CrabApp.app"

step "bundle"
swift package --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product CrabApp --configuration "$CONFIGURATION" --sign -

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
mkdir -p "$RESOURCES/Licenses"
cp Vendor/CefSwift/LICENSE "$RESOURCES/Licenses/CefSwift.txt"
cp Vendor/CefSwift/Sources/CCef/LICENSE.CEF.txt "$RESOURCES/Licenses/CEF.txt"
if [ -f .build/checkouts/SwiftTerm/LICENSE ]; then
    cp .build/checkouts/SwiftTerm/LICENSE "$RESOURCES/Licenses/SwiftTerm.txt"
fi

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

# An update feed is a release decision, not a build default: no key means no request. `release.sh`
# injects this too; doing it here as well lets a local build exercise the feed and install paths.
if [ -n "${CRAB_UPDATE_FEED_URL:-}" ]; then
    case "$CRAB_UPDATE_FEED_URL" in
        https://*) ;;
        *) fail "CRAB_UPDATE_FEED_URL must be an HTTPS address" ;;
    esac
    set_plist CrabUpdateFeedURL "$CRAB_UPDATE_FEED_URL"
    printf '   CrabUpdateFeedURL = %s\n' "$CRAB_UPDATE_FEED_URL"
fi

# Privacy usage strings. macOS does not prompt for these: the first time Chromium touches one of
# these capabilities, TCC **terminates the process** (SIGABRT, "attempted to access privacy-sensitive
# data without a usage description"). Camera, microphone and location were already declared;
# Bluetooth was not, and a Google sign-in passkey attempt was enough to reach CoreBluetooth through
# Chrome's caBLE/hybrid fallback and kill the app mid-login. Every key here is asserted in `verify`.
set_plist NSCameraUsageDescription "Websites you approve can request video capture."
set_plist NSMicrophoneUsageDescription "Websites you approve can request audio capture."
set_plist NSLocationUsageDescription "Websites you approve can request your location."
set_plist NSBluetoothAlwaysUsageDescription "Websites you approve can request nearby Bluetooth devices."
# The pre-macOS-11 spelling, still read by older systems. Same capability, same sentence.
set_plist NSBluetoothPeripheralUsageDescription "Websites you approve can request nearby Bluetooth devices."
printf '   %s\n' "$RESOURCES/$ICON_NAME.icns"
printf '   CFBundleIconFile = %s, CFBundleName = %s\n' "$ICON_NAME" "$APP_NAME"

# Finder caches the icon per bundle path and mtime; without this an already-open Finder window
# keeps showing the old one and it looks like the step did nothing.
touch "$APP"

step "bundle the agent clients"
swift build --configuration "$CONFIGURATION" --product crab
swift build --configuration "$CONFIGURATION" --product crab-mcp
BIN_DIR=$(swift build --configuration "$CONFIGURATION" --show-bin-path)

# AppleScript surface (§10 step 9): copy the sdef into the bundle and inject plist keys.
SDEF_SOURCE="applescript/CrabScape.sdef"
SDEF_DEST="$RESOURCES/CrabScape.sdef"
cp "$SDEF_SOURCE" "$SDEF_DEST"
/usr/libexec/PlistBuddy -c 'Delete :NSAppleScriptEnabled' "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c 'Add :NSAppleScriptEnabled bool true' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :OSAScriptingDefinition' "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c 'Add :OSAScriptingDefinition string CrabScape.sdef' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :NSScriptCommandSupported' "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c 'Add :NSScriptCommandSupported bool true' "$APP/Contents/Info.plist"
printf '   sdef = %s\n' "$SDEF_DEST"
printf '   NSAppleScriptEnabled = true\n'
printf '   OSAScriptingDefinition = CrabScape.sdef\n'
printf '   NSScriptCommandSupported = true\n'

# Signing identity: an explicit CRAB_SIGNING_IDENTITY wins; otherwise the first valid codesigning
# identity, so a renewed developer certificate is picked up with no extra setup. Falling back to
# ad-hoc is supported and normal — it just cannot carry keychain-access-groups (see `sign`).
IDENTITY="${CRAB_SIGNING_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' 'NF > 1 { print $2; exit }')
fi

for client in crab crab-mcp; do
    [ -x "$BIN_DIR/$client" ] || fail "$client was not built"
    cp "$BIN_DIR/$client" "$APP/Contents/MacOS/$client"
    codesign --force --sign "${IDENTITY:--}" "$APP/Contents/MacOS/$client" || fail "could not sign $client"
done

step "sign (the bundle changed, so the old seal is broken)"
if [ -n "$IDENTITY" ]; then
    # The plist is part of the seal, so it is finished **before** the signature is applied.
    #
    # `CrabSystemKeychain` is deliberately separate from `CrabDistribution`: this is a development
    # bundle that should use the real keychain because its identity is now stable, but it is not a
    # distribution build and must not also flip on the renderer sandbox (release.sh owns that).
    /usr/libexec/PlistBuddy -c 'Delete :CrabSystemKeychain' "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c 'Add :CrabSystemKeychain bool true' "$APP/Contents/Info.plist"
    ENTITLEMENTS=$(scripts/render-entitlements.sh "$IDENTITY" "$APP") || fail "could not render entitlements"
    codesign --force --deep --sign "$IDENTITY" --entitlements "$ENTITLEMENTS" "$APP" \
        || fail "signing with '$IDENTITY' failed"
    printf '   signed with %s\n' "$IDENTITY"
else
    /usr/libexec/PlistBuddy -c 'Delete :CrabSystemKeychain' "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    codesign --force --deep --sign - "$APP" || fail "ad-hoc signing failed"
    printf '   ad-hoc signature (local development)\n'
    printf '   note: no valid signing identity — Touch ID passkeys and the real keychain stay off\n'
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

# A missing privacy string is not a warning. TCC **kills** the process the first time the capability
# is used, and the symptom — a crash during an unrelated sign-in flow — points nowhere near the
# plist. Assert every capability the engine can actually reach, so adding one without a string
# fails the build instead of someone's login.
privacy_keys="NSCameraUsageDescription
NSMicrophoneUsageDescription
NSLocationUsageDescription
NSBluetoothAlwaysUsageDescription
NSBluetoothPeripheralUsageDescription"
privacy_count=0
for key in $privacy_keys; do
    value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist" 2>/dev/null || echo "")
    [ -n "$value" ] \
        || fail "$key is missing — macOS terminates the app (TCC SIGABRT) the first time Chromium asks for that capability"
    privacy_count=$((privacy_count + 1))
done
printf '   %s privacy usage strings present\n' "$privacy_count"

# Passkeys are the one capability that fails *silently*: without the group, Chromium simply disables
# the Touch ID authenticator and the app looks fine until someone tries to sign in with a passkey.
if [ -n "$IDENTITY" ]; then
    if [ -f "$APP/Contents/embedded.provisionprofile" ]; then
        codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "org.chromium.Chromium.webauthn" \
            || fail "a provisioning profile is embedded but no WebAuthn keychain group was signed in"
        printf '   passkeys: enabled (keychain group signed)\n'
    else
        # Emitting the group without a profile is not a smaller failure than omitting it: macOS
        # kills the app at exec, so its absence here is the correct, launchable state.
        printf '   passkeys: off (no provisioning profile — see SIGNING.md)\n'
    fi
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CrabSystemKeychain' "$APP/Contents/Info.plist" 2>/dev/null)" = "true" ] \
        || fail "CrabSystemKeychain is not true — the app would run on CEF's mock keychain"
    printf '   system keychain enabled\n'
fi

if codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    printf '   signature verifies\n'
else
    fail "the bundle signature does not verify"
fi

printf '\n\033[32mReady\033[0m — open "%s"\n' "$APP"
printf '   note: the executable is still CrabApp (the SwiftPM target was not renamed), so\n'
printf '         `pkill -9 -f CrabApp` and AppleScript'"'"'s process name remain correct.\n'
