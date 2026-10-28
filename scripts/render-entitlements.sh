#!/usr/bin/env bash
#
# Render the app's entitlements for one signing identity, and print the path.
#
#   scripts/render-entitlements.sh "Apple Development: Name (TEAM)" [path/to/App.app]
#
# Two things are decided here, both because getting them wrong is expensive.
#
# 1. **Sandbox entitlements are omitted.** This browser runs with the App Sandbox off, by decision
#    (SIGNING.md). `com.apple.security.device.camera` and friends only mean anything inside a
#    sandbox; outside one, TCC reads the `NS*UsageDescription` strings instead, and `bundle.sh`
#    asserts those. Declaring sandbox entitlements on an unsandboxed app is at best inert.
#
# 2. **`keychain-access-groups` is conditional on a provisioning profile.** macOS treats it as a
#    restricted entitlement: signed with a bare certificate and no embedded profile, the process is
#    killed at exec (measured: SIGKILL, exit 137, no output). So it is only emitted when the bundle
#    actually carries `Contents/embedded.provisionprofile`, and the reason is printed either way.
#
# The group's *suffix* is not ours to choose. Chromium's Touch ID WebAuthn backend looks for a group
# ending in `.org.chromium.Chromium.webauthn` and disables the platform authenticator otherwise:
#   FIDO: Touch ID authenticator unavailable ... Expected value: .org.chromium.Chromium.webauthn
# Naming the group `<bundle>.webauthn` — as SIGNING.md once suggested — silently keeps passkeys off.
set -euo pipefail

IDENTITY="${1:?usage: render-entitlements.sh <codesigning identity> [app path]}"
APP="${2:-}"
HERE=$(cd "$(dirname "$0")" && pwd)

OUT=$(mktemp -t crab-entitlements).plist
cp "$HERE/entitlements/app.plist" "$OUT"

# Replace rather than assume absent, so repeated renders stay idempotent.
/usr/libexec/PlistBuddy -c "Delete :keychain-access-groups" "$OUT" >/dev/null 2>&1 || true

if [ -n "$APP" ] && [ -f "$APP/Contents/embedded.provisionprofile" ]; then
    CERT=$(security find-certificate -c "$IDENTITY" -p 2>/dev/null || true)
    [ -n "$CERT" ] || { echo "render-entitlements: no certificate for '$IDENTITY'" >&2; exit 1; }
    TEAM=$(printf '%s' "$CERT" \
        | openssl x509 -noout -subject -nameopt sep_multiline 2>/dev/null \
        | awk -F'=' '/^[[:space:]]*OU=/{gsub(/[[:space:]]/, "", $2); print $2; exit}')
    [ -n "$TEAM" ] || { echo "render-entitlements: no Team ID (OU) in '$IDENTITY'" >&2; exit 1; }

    /usr/libexec/PlistBuddy -c "Add :keychain-access-groups array" "$OUT"
    /usr/libexec/PlistBuddy -c "Add :keychain-access-groups:0 string $TEAM.org.chromium.Chromium.webauthn" "$OUT"
    printf '   passkeys: enabled (%s.org.chromium.Chromium.webauthn)\n' "$TEAM" >&2
else
    printf '   passkeys: off — keychain-access-groups needs an embedded provisioning profile,\n' >&2
    printf '             and macOS SIGKILLs the app at launch without one\n' >&2
fi

printf '%s\n' "$OUT"
