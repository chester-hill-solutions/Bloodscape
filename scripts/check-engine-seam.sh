#!/usr/bin/env bash
#
# Enforces the engine seam (ARCHITECTURE.md §1).
#
# Rule: only CefEngine/ and CrabApp/ may import the CEF kit. Everything above the seam —
# EngineBridge, BaseKit, UI, Features, AgentSurface — must be engine-agnostic, because that is
# what keeps the CEF decision reversible and what would let a WKWebView backend drop in without
# touching product code.
#
# A convention that is not checked is a convention that erodes, so this runs in CI and can be
# run locally. Wire it up as a pre-commit hook or a CI step.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# Targets permitted to know about CEF.
ALLOWED_DIRS=("Sources/CefEngine" "Sources/CrabApp")

# Modules that constitute the seam violation if imported.
FORBIDDEN='(CefKit|CefSwiftUI|CCef|CCefAppKit)'
IMPORT_RE="^[[:space:]]*(@_exported[[:space:]]+)?import[[:space:]]+${FORBIDDEN}([[:space:]]|$)"

violations=0
checked=0

for dir in Sources/*/; do
    [ -d "$dir" ] || continue
    name="${dir%/}"

    skip=0
    for allowed in "${ALLOWED_DIRS[@]}"; do
        [ "$name" = "$allowed" ] && skip=1 && break
    done
    [ "$skip" -eq 1 ] && continue

    checked=$((checked + 1))

    # -E extended regex, -r recursive, -n line numbers.
    if matches=$(grep -rEn "$IMPORT_RE" "$dir" 2>/dev/null) && [ -n "$matches" ]; then
        printf '%s\n' "$matches" | sed 's/^/  /' >&2
        echo "  ^^ forbidden CEF import in $name" >&2
        violations=$((violations + 1))
    fi
done

echo "checked $checked target(s) above the seam"

if [ "$violations" -gt 0 ]; then
    echo "FAIL: engine seam violated in $violations target(s)." >&2
    echo "      Only ${ALLOWED_DIRS[*]} may import CEF." >&2
    exit 1
fi

echo "PASS: engine seam intact — only ${ALLOWED_DIRS[*]} may import CEF."
