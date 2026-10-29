#!/usr/bin/env bash
#
# Write the update manifest a published release points at.
#
#   scripts/update-feed.sh \
#       --version 0.2.0 \
#       --archive dist/CrabScape-0.2.0.zip \
#       --url https://releases.example.com/CrabScape-0.2.0.zip \
#       --notes-file dist/release-notes.md \
#       --minimum-supported 0.1.0
#
# The digest is the whole point. `Check for Updates` can offer a download without one, but only a
# feed with `sha256` lets the app **install** the update: the downloader refuses bytes that do not
# match, and the installer then requires the bundle to be signed by the same Apple team as the
# running app. A manifest without a digest is a working feed and a non-installing update.
#
# Upload the JSON next to the archive, and point the release at it with
# `CRAB_UPDATE_FEED_URL=https://…/update-feed.json scripts/release.sh --notarize`.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

fail() { printf 'update-feed: %s\n' "$1" >&2; exit 1; }
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

VERSION=""
ARCHIVE=""
URL=""
NOTES_FILE=""
MINIMUM=""
OUT="dist/update-feed.json"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version) VERSION="${2:-}"; shift 2 ;;
        --archive) ARCHIVE="${2:-}"; shift 2 ;;
        --url) URL="${2:-}"; shift 2 ;;
        --notes-file) NOTES_FILE="${2:-}"; shift 2 ;;
        --minimum-supported) MINIMUM="${2:-}"; shift 2 ;;
        --out) OUT="${2:-}"; shift 2 ;;
        --help)
            sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) fail "unknown argument: $1" ;;
    esac
done

[ -n "$VERSION" ] || fail "--version is required"
[ -n "$ARCHIVE" ] || fail "--archive is required"
[ -n "$URL" ] || fail "--url is required"
[ -f "$ARCHIVE" ] || fail "no archive at $ARCHIVE"

step "validate"
python3 - "$VERSION" "$URL" "${MINIMUM:-}" "$ARCHIVE" <<'PY'
import re, sys
version, url, minimum, archive = sys.argv[1:5]
if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', version):
    raise SystemExit('update-feed: --version must contain one to three numeric components')
if minimum and not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', minimum):
    raise SystemExit('update-feed: --minimum-supported must contain one to three numeric components')
if not url.startswith('https://') or any(c.isspace() for c in url):
    raise SystemExit('update-feed: --url must be an HTTPS address without whitespace')
if '#' in url or '@' in url:
    raise SystemExit('update-feed: --url must not carry credentials or a fragment')
if not archive.lower().endswith('.zip'):
    raise SystemExit('update-feed: --archive must be a .zip (the app installs with ditto)')
PY
printf '   version %s, archive %s\n' "$VERSION" "$ARCHIVE"

step "digest"
DIGEST=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
[ "${#DIGEST}" -eq 64 ] || fail "shasum did not produce a SHA-256"
BYTES=$(wc -c < "$ARCHIVE" | tr -d ' ')
printf '   sha256 %s (%s bytes)\n' "$DIGEST" "$BYTES"

step "manifest"
mkdir -p "$(dirname "$OUT")"
python3 - "$OUT" "$VERSION" "$URL" "$DIGEST" "${MINIMUM:-}" "${NOTES_FILE:-}" <<'PY'
import json, sys
from pathlib import Path
out, version, url, digest, minimum, notes_file = sys.argv[1:7]
manifest = {"version": version, "downloadURL": url, "sha256": digest}
if minimum:
    manifest["minimumSupportedVersion"] = minimum
if notes_file:
    notes = Path(notes_file).read_text(encoding="utf-8").strip()
    if notes:
        manifest["notes"] = notes
Path(out).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY

step "verify"
python3 - "$OUT" <<'PY'
import json, sys
from pathlib import Path
manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
for key in ("version", "downloadURL", "sha256"):
    if key not in manifest:
        raise SystemExit(f'update-feed: written manifest is missing {key}')
digest = manifest["sha256"]
if len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
    raise SystemExit('update-feed: written manifest has an invalid digest')
print(f'   {manifest["version"]} -> {manifest["downloadURL"]}')
PY
printf '\n\033[32mReady\033[0m — publish %s, then set CRAB_UPDATE_FEED_URL to its HTTPS address\n' "$OUT"
