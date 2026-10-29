#!/usr/bin/env bash
# Developer ID packaging. Does not publish or upload unless --notarize is explicitly selected.
# See https://github.com/chromiumembedded/cef/blob/master/docs/code_signing.md and
# https://developer.apple.com/documentation/security/customizing-the-notarization-workflow.
# Credentials remain in Keychain; no Apple password or private key enters this script.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

fail() { printf 'release: %s\n' "$1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }
MODE="${1:---preflight}"
case "$MODE" in
    --preflight|--package|--notarize) ;;
    --help)
        cat <<'HELP'
Usage: scripts/release.sh [--preflight | --package | --notarize]

Required environment:
  CRAB_SIGNING_IDENTITY  Exact Developer ID Application identity name or SHA-1.
  CRAB_NOTARY_PROFILE    Existing notarytool Keychain profile name.
  CRAB_VERSION           Release version, for example 0.2.0.
  CRAB_BUILD_NUMBER      Positive integer build number.

Optional environment:
  CRAB_UPDATE_FEED_URL   HTTPS feed address to embed in the app.
  CRAB_UPDATE_ARCHIVE_URL HTTPS address where the notarized zip will be published. When set,
                         dist/update-feed.json is written with the artifact's SHA-256.
  CRAB_MINIMUM_SUPPORTED_VERSION  Oldest build the feed still supports.

--preflight (default) checks credentials, tools and runtime policy without building.
--package runs checks, bundles and signs a candidate; it does not upload it.
--notarize also submits that candidate to Apple, staples and verifies acceptance.

No release has been validated until its signed, sandboxed build passes a real launch smoke test.
HELP
        exit 0 ;;
    *) fail "unknown mode; use --help" ;;
esac
[ "$#" -le 1 ] || fail "only one mode is accepted"

if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

step "preflight"
[ -n "${CRAB_SIGNING_IDENTITY:-}" ] || fail "CRAB_SIGNING_IDENTITY is required; ad-hoc signing cannot produce a release"
[ "$CRAB_SIGNING_IDENTITY" != "-" ] || fail "ad-hoc signing cannot produce a release"
[ -n "${CRAB_NOTARY_PROFILE:-}" ] || fail "CRAB_NOTARY_PROFILE must name existing notarytool credentials in Keychain"
[ -n "${CRAB_VERSION:-}" ] || fail "CRAB_VERSION is required"
[ -n "${CRAB_BUILD_NUMBER:-}" ] || fail "CRAB_BUILD_NUMBER is required"
python3 - "$CRAB_VERSION" "$CRAB_BUILD_NUMBER" <<'PY' || exit 1
import re, sys
if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', sys.argv[1]):
    sys.exit('release: CRAB_VERSION must contain one to three numeric components')
if not re.fullmatch(r'[1-9][0-9]*', sys.argv[2]):
    sys.exit('release: CRAB_BUILD_NUMBER must be a positive integer')
PY

for tool in codesign security xcrun ditto swift; do
    command -v "$tool" >/dev/null || fail "missing tool: $tool"
done
xcrun --find notarytool >/dev/null || fail "notarytool is unavailable"
xcrun --find stapler >/dev/null || fail "stapler is unavailable"

security find-identity -v -p codesigning | python3 -c '
import re, sys
requested = sys.argv[1]
identities = re.findall(r"\b([A-Fa-f0-9]{40})\s+\"([^\"]+)\"", sys.stdin.read())
if not any(name.startswith("Developer ID Application:") and
           (requested == name or requested.lower() == fingerprint.lower())
           for fingerprint, name in identities):
    sys.exit("release: the requested valid Developer ID Application identity is not installed")
' "$CRAB_SIGNING_IDENTITY" || exit 1

# This read-only request validates the profile, including its account authentication.
xcrun notarytool history --keychain-profile "$CRAB_NOTARY_PROFILE" --output-format json >/dev/null \
    || fail "notarytool could not authenticate with that Keychain profile"

for entitlement in scripts/entitlements/*.plist; do
    plutil -lint "$entitlement" >/dev/null || fail "invalid entitlement file: $entitlement"
done
./scripts/release-threat-review.sh || fail "the release threat-model review is not current"
python3 - <<'PY' || exit 1
from pathlib import Path
source = Path('Sources/CrabApp/CrabMain.swift').read_text()
if 'CrabDistribution' not in source:
    raise SystemExit('release: the app has no distribution runtime policy; sandbox/keychain policy must be wired before packaging')
helper = Path('Vendor/CefSwift/Sources/CefKit/CefRuntime.swift')
if not helper.exists() or 'ccef_sandbox_initialize' not in helper.read_text():
    raise SystemExit('release: the resolved CEF helper has no Chromium sandbox bootstrap')
PY
printf 'Developer ID, notary profile, runtime policy and tools are present.\n'
[ "$MODE" != "--preflight" ] || exit 0

step "source checks"
./scripts/check.sh

step "bundle release candidate"
CRAB_CONFIGURATION=release ./scripts/bundle.sh
APP="$PWD/dist/CrabScape.app"
PLIST="$APP/Contents/Info.plist"
FRAMEWORK="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
[ -f "$FRAMEWORK/Libraries/libcef_sandbox.dylib" ] || fail "the bundled CEF sandbox library is missing"
for client in crab crab-mcp; do
    [ -x "$APP/Contents/MacOS/$client" ] || fail "the bundled $client client is missing"
done

# This signed metadata selects Chromium sandbox + system Keychain before CEF initializes.
/usr/libexec/PlistBuddy -c 'Delete :CrabDistribution' "$PLIST" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c 'Add :CrabDistribution bool true' "$PLIST"
for key in CFBundleShortVersionString CFBundleVersion; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$PLIST" >/dev/null 2>&1 || true
done
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $CRAB_VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $CRAB_BUILD_NUMBER" "$PLIST"

# A release owner supplies the update feed. No server or credential is invented by the app.
python3 - "$PLIST" "${CRAB_UPDATE_FEED_URL:-}" <<'PYFEED'
from pathlib import Path
import plistlib, sys
from urllib.parse import urlsplit
path = Path(sys.argv[1])
feed = sys.argv[2]
if feed:
    parts = urlsplit(feed)
    if parts.scheme != 'https' or not parts.hostname or parts.username or parts.password or parts.fragment or any(c.isspace() for c in feed):
        raise SystemExit('release: CRAB_UPDATE_FEED_URL must be an HTTPS URL without credentials or a fragment')
    with path.open('rb') as handle:
        metadata = plistlib.load(handle)
    metadata['CrabUpdateFeedURL'] = feed
    with path.open('wb') as handle:
        plistlib.dump(metadata, handle)
PYFEED

step "sign nested code from the inside out"
PAYLOAD="$FRAMEWORK"
if [ -d "$FRAMEWORK/Versions/Current" ]; then
    PAYLOAD=$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve())' "$FRAMEWORK/Versions/Current")
fi
while IFS= read -r -d '' library; do
    if file -b "$library" | grep -q 'Mach-O'; then
        codesign --force --sign "$CRAB_SIGNING_IDENTITY" --timestamp "$library"
        codesign --verify --strict "$library"
    fi
done < <(find "$PAYLOAD/Libraries" -type f -print0)
codesign --force --sign "$CRAB_SIGNING_IDENTITY" --timestamp "$FRAMEWORK"
for role in "" " (Alerts)" " (GPU)" " (Plugin)" " (Renderer)"; do
    helper="$APP/Contents/Frameworks/CrabApp Helper${role}.app"
    [ -d "$helper" ] || fail "required CEF helper is missing: $helper"
    entitlement="scripts/entitlements/helper.plist"
    case "$role" in " (GPU)"|" (Renderer)") entitlement="scripts/entitlements/jit-helper.plist" ;; esac
    codesign --force --sign "$CRAB_SIGNING_IDENTITY" --options runtime --timestamp --entitlements "$entitlement" "$helper"
done
for client in crab crab-mcp; do
    codesign --force --sign "$CRAB_SIGNING_IDENTITY" --options runtime --timestamp "$APP/Contents/MacOS/$client"
done
ENTITLEMENTS=$(scripts/render-entitlements.sh "$CRAB_SIGNING_IDENTITY" "$APP") \
    || fail "could not render entitlements for '$CRAB_SIGNING_IDENTITY'"
codesign --force --sign "$CRAB_SIGNING_IDENTITY" --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

step "release boundary smoke"
CRAB_BUNDLE="$APP" ./scripts/release-boundary-smoke.sh

CANDIDATE="$PWD/dist/CrabScape-$CRAB_VERSION-candidate.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$CANDIDATE"
if [ "$MODE" = "--package" ]; then
    printf '\nSigned candidate (not notarized): %s\n' "$CANDIDATE"
    exit 0
fi

step "submit to Apple for notarization"
RESULT="$PWD/dist/notarization-result.json"
xcrun notarytool submit "$CANDIDATE" --keychain-profile "$CRAB_NOTARY_PROFILE" --wait --output-format json > "$RESULT"
python3 - "$RESULT" <<'PY' || exit 1
import json, sys
result = json.load(open(sys.argv[1]))
if result.get('status') != 'Accepted':
    raise SystemExit('release: notarization was not accepted; inspect dist/notarization-result.json and retrieve the submission log before retrying')
PY
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
spctl --assess --type execute --verbose=2 "$APP"

step "notarized boundary smoke"
CRAB_BUNDLE="$APP" ./scripts/release-boundary-smoke.sh

FINAL="$PWD/dist/CrabScape-$CRAB_VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$FINAL"
shasum -a 256 "$FINAL"

# The feed is generated from the **notarized artifact**, not from an earlier candidate: the digest
# in the manifest is what the app checks before it will install anything, so a digest of any other
# file would refuse the real download.
if [ -n "${CRAB_UPDATE_ARCHIVE_URL:-}" ]; then
    step "update manifest"
    manifest_args=(
        --version "$CRAB_VERSION"
        --archive "$FINAL"
        --url "$CRAB_UPDATE_ARCHIVE_URL"
        --out "$PWD/dist/update-feed.json"
    )
    if [ -n "${CRAB_MINIMUM_SUPPORTED_VERSION:-}" ]; then
        manifest_args+=(--minimum-supported "$CRAB_MINIMUM_SUPPORTED_VERSION")
    fi
    ./scripts/update-feed.sh "${manifest_args[@]}"
fi

printf '\nNotarized package: %s\nValidate installation, renderer startup, input and relaunch on a clean Mac before publishing.\n' "$FINAL"
