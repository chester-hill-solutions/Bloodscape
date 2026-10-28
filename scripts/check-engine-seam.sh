#!/usr/bin/env bash
#
# Enforces the two dependency seams.
#
# Rule 1 (ARCHITECTURE.md §1): only CefEngine/ and CrabApp/ may import the CEF kit. Everything above
# the seam — EngineBridge, BaseKit, UI, Features, AgentSurface — must be engine-agnostic, because that
# is what keeps the CEF decision reversible.
#
# Rule 2 (TERMINAL-PANEL.md): only TerminalKit/ may import SwiftTerm. The terminal component is the
# same shape of risk as the engine — a large third-party dependency we may want to swap — so it is
# quarantined the same way. CrabApp is deliberately **not** exempt: it composes the app, it does not
# render a terminal.
#
# A convention that is not checked is a convention that erodes, so this runs in CI and can be
# run locally. Wire it up as a pre-commit hook or a CI step.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# check_seam <label> <forbidden-module-regex> <allowed-dir> [allowed-dir...]
check_seam() {
    local label="$1" forbidden="$2"; shift 2
    local allowed_dirs=("$@")
    local import_re="^[[:space:]]*(@_exported[[:space:]]+)?import[[:space:]]+${forbidden}([[:space:]]|$)"
    local violations=0 checked=0

    for dir in Sources/*/; do
        [ -d "$dir" ] || continue
        local name="${dir%/}"
        local skip=0
        for allowed in "${allowed_dirs[@]}"; do
            [ "$name" = "$allowed" ] && skip=1 && break
        done
        [ "$skip" -eq 1 ] && continue

        checked=$((checked + 1))

        # -E extended regex, -r recursive, -n line numbers.
        if matches=$(grep -rEn "$import_re" "$dir" 2>/dev/null) && [ -n "$matches" ]; then
            printf '%s\n' "$matches" | sed 's/^/  /' >&2
            echo "  ^^ forbidden import in $name ($label seam)" >&2
            violations=$((violations + 1))
        fi
    done

    echo "checked $checked target(s) for the $label seam (allowed: ${allowed_dirs[*]})"
    [ "$violations" -eq 0 ]
}

failed=0
check_seam "engine" '(CefKit|CefSwiftUI|CCef|CCefAppKit)' "Sources/CefEngine" "Sources/CrabApp" || failed=1
check_seam "terminal" 'SwiftTerm' "Sources/TerminalKit" || failed=1

if [ "$failed" -ne 0 ]; then
    echo "FAIL: a dependency seam was violated." >&2
    echo "      CEF may be imported only by Sources/CefEngine, Sources/CrabApp." >&2
    echo "      SwiftTerm may be imported only by Sources/TerminalKit." >&2
    exit 1
fi

echo "PASS: engine seam (CEF → CefEngine/CrabApp) and terminal seam (SwiftTerm → TerminalKit) intact."
