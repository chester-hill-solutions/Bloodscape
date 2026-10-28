#!/usr/bin/env bash
#
# Refuse a log call that interpolates a page-derived value.
#
# The rule is not style. A page authors its own title, URL, favicon and text; those values are
# attacker-controlled and must not accumulate in a structured log that is copied into bug reports.
# `AppLog` carries the rule in its documentation, and this gate catches the common way it erodes:
# someone logs a `URL` or a page title because it is convenient at the call site.
#
# It is deliberately a source-shaped check rather than a type check: `Logger` accepts any
# interpolation, so the compiler cannot enforce this one. The false-negative cost is accepted; the
# false-positive cost is one line of explanation in the failure.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# Values a web page authors. App-owned values (ids, counts, flags, enum names, versions) are not
# in this list and are the ones a log should carry.
page_derived='\.(url|title|text|query|favicon|absoluteString)|pageContent|searchQuery|arguments\[|\.message'

calls=$(grep -RInE 'AppLog\.(launch|engine|workspace|agent|policy|update)\.' Sources --include='*.swift' || true)
hits=$(printf '%s\n' "$calls" | grep -E "$page_derived" || true)

if [ "${1:-}" = "--self-test" ]; then
    if ! printf '%s\n' 'AppLog.engine.error("failed \(tab.url)")' | grep -qE "$page_derived"; then
        printf 'log hygiene self-test: the planted page URL did not match\n' >&2
        exit 1
    fi
    printf 'log hygiene self-test: ok\n'
    exit 0
fi

if [ -n "$hits" ]; then
    printf 'log hygiene: a page-derived value appears in a log call:\n%s\n' "$hits" >&2
    printf 'Log an app-owned id, count, flag, enum name or error code instead.\n' >&2
    exit 1
fi

printf 'log hygiene: %s log call(s), no page-derived values\n' "$(printf '%s\n' "$calls" | grep -c . || true)"
