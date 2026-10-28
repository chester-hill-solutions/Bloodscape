#!/usr/bin/env bash
#
# Proves the no-ambush gate can fail (INTERACTION-SURFACE-PLAN.md, G3).
#
# A gate that has never failed is a gate that has never been tested. This runs the real gate on
# the real tree, then on two planted fixtures that must be refused. It is wired into check.sh, so
# the gate and its own test land together.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

failures=0
note() { printf '%s\n' "$1" >&2; }

# 1. The real tree must pass.
if ! ./scripts/check-no-ambush.sh; then
    note "selftest: the real tree must pass"
    failures=$((failures + 1))
fi

fixture() {
    local name="$1" body="$2"
    local relative_path="${3:-Sources/AgentSurface/Planted.swift}"
    local tmp
    tmp="$(mktemp -d)"
    mkdir -p "$(dirname "$tmp/$relative_path")"
    printf '%s\n' "$body" > "$tmp/$relative_path"
    if NO_AMBUSH_ROOT="$tmp" ./scripts/check-no-ambush.sh >/dev/null 2>&1; then
        note "selftest: planted $name must fail"
        failures=$((failures + 1))
    fi
    rm -rf "$tmp"
}

# 2. A planted focus call in an agent-reachable region must fail.
fixture "focusAddressBar()" 'func planted() { focusAddressBar() }'

# 3. A planted command-dispatch bypass must fail.
fixture "perform(CommandID)" 'func planted() { perform(CommandID("cmd.newTab")) }'

# The new sharing and work seams receive the same protection as the original agent protocols.
fixture "focus in cooperation seam" 'func agentAuthorizeOperation() { focusAddressBar() }' \
    'Sources/BaseKit/AgentCooperation.swift'
fixture "context change in work seam" 'func agentSubmitWork() { select(item: id) }' \
    'Sources/BaseKit/WorkItem.swift'

# 4. A planted context call in an agent extension block must fail. This one is built in the real
#    tree shape, because the block detector is what is under test.
tmp="$(mktemp -d)"
mkdir -p "$tmp/Sources/Features"
cat > "$tmp/Sources/Features/Planted.swift" <<'SWIFT'
extension BrowserController: AgentActionPerforming {
    public func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
        select(space: SpaceID(rawValue: "sp_x")!)
        return SidebarItemID(rawValue: "si_x")!
    }
}
SWIFT
if NO_AMBUSH_ROOT="$tmp" ./scripts/check-no-ambush.sh >/dev/null 2>&1; then
    note "selftest: a planted select(space:) inside an agent extension block must fail"
    failures=$((failures + 1))
fi
rm -rf "$tmp"

if [ "$failures" -gt 0 ]; then
    printf '\033[31mFAILED\033[0m — %d selftest assertion(s) failed\n' "$failures" >&2
    exit 1
fi

printf '\033[32mPASS\033[0m: the gate refuses every planted violation and passes the real tree.\n'
