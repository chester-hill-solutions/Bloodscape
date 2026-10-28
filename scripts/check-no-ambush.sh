#!/usr/bin/env bash
#
# Enforces the no-ambush invariant (INTERACTION-SURFACE-PLAN.md, D6).
#
# Rule: an agent-reachable source may not take focus or change what the person is looking at.
# Forbidden calls: activate(pane:), select(space:), select(item:), focusAddressBar(),
# revealActiveTab(), and perform(CommandID) (the command-dispatch bypass).
#
# SCOPE, and why it is narrower than "all of Sources":
#   The same verbs are legitimate on *person* paths (a sidebar click, a command, a tap). Scanning
#   all of Features would fail on the clean tree and force a fragile allow-list. The agent can only
#   reach the controller through the four `extension BrowserController: Agent…` blocks and through
#   AgentSurface, so those are the regions that matter. The rest of the product is person-reachable
#   by construction and is covered by the `ViewSignature` test (G10), not by this lexical scan.
#
# LIMITS, stated plainly: this is a lexical scan. It catches a *new direct call* in an
# agent-reachable region. It cannot see an indirect effect (a view condition, an assignment, a
# helper that later calls a verb). G10 is the second net. A gate that claims more than it does is
# worse than no gate.
#
# Baseline: scripts/no-ambush-baseline.txt holds `path:line` entries for a known violation that
# cannot be fixed in the same change. It is EMPTY at landing, and a stale entry fails the gate, so
# the ratchet only turns down.
#
#   ./scripts/check-no-ambush.sh
#   NO_AMBUSH_ROOT=/tmp/fixture ./scripts/check-no-ambush.sh   # used by the self-test
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

ROOT="${NO_AMBUSH_ROOT:-.}"
BASELINE="$ROOT/scripts/no-ambush-baseline.txt"

python3 - "$ROOT" "$BASELINE" <<'PY'
import os
import re
import sys

root = sys.argv[1]
baseline_path = sys.argv[2]

forbidden = re.compile(
    r"(activate\(pane:|select\(space:|select\(item:|focusAddressBar\(\)|"
    r"revealActiveTab\(\)|perform\(CommandID)"
)

# The always-forbidden regions: the agent surface and the agent-facing protocol/model files.
always_files = set()
agent_surface = os.path.join(root, "Sources", "AgentSurface")
for dirpath, _, filenames in os.walk(agent_surface):
    for name in filenames:
        if name.endswith(".swift"):
            always_files.add(os.path.join(dirpath, name))

for name in (
    "AgentActionPerforming.swift",
    "AgentPageActing.swift",
    "AgentPageReading.swift",
    "AgentNavigationObserving.swift",
    "AgentSurfaceControlling.swift",
    "AgentCooperation.swift",
    "WorkItem.swift",
    "PersonTurn.swift",
):
    path = os.path.join(root, "Sources", "BaseKit", name)
    if os.path.exists(path):
        always_files.add(path)


def agent_block_ranges(path):
    """Line ranges (0-based, inclusive) of every `extension BrowserController: Agent…` block."""
    ranges = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        lines = handle.read().splitlines()
    index = 0
    while index < len(lines):
        if re.match(r"^\s*extension\s+BrowserController\s*:\s*Agent", lines[index]):
            start = index
            end = index + 1
            while end < len(lines) and lines[end] != "}":
                end += 1
            ranges.append((start, end))
            index = end + 1
        else:
            index += 1
    return ranges


baseline = set()
if os.path.exists(baseline_path):
    with open(baseline_path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if line and not line.startswith("#"):
                baseline.add(line)

checked_files = set()
block_count = 0
matches = []  # (path, 1-based line, text)

sources = os.path.join(root, "Sources")
for dirpath, _, filenames in os.walk(sources):
    for name in filenames:
        if not name.endswith(".swift"):
            continue
        path = os.path.join(dirpath, name)
        is_always = path in always_files
        ranges = agent_block_ranges(path)
        block_count += len(ranges)
        if not is_always and not ranges:
            continue
        checked_files.add(path)
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
        for index, line in enumerate(lines):
            if not forbidden.search(line):
                continue
            if is_always or any(start <= index <= end for start, end in ranges):
                matches.append((path, index + 1, line.strip()))

matched_baseline = set()
violations = []
for path, line_number, text in matches:
    key = f"{path}:{line_number}"
    if key in baseline:
        matched_baseline.add(key)
    else:
        violations.append((path, line_number, text))

stale = sorted(baseline - matched_baseline)

print(
    f"checked {len(checked_files)} agent-reachable file(s) "
    f"and {block_count} agent extension block(s)"
)

for path, line_number, text in violations:
    print(f"  {path}:{line_number}: {text}", file=sys.stderr)
for entry in stale:
    print(f"  stale baseline entry: {entry}", file=sys.stderr)

if violations or stale:
    print(
        f"FAIL: {len(violations)} no-ambush violation(s), "
        f"{len(stale)} stale baseline entr(ies).",
        file=sys.stderr,
    )
    sys.exit(1)

print("PASS: no agent-reachable focus/context call and no perform(CommandID) bypass.")
PY
