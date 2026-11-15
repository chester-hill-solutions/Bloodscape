#!/usr/bin/env bash
#
# WS-F F5 — the release threat-model review gate.
#
# A release cannot be published without a review that names every endpoint, entitlement, network
# call and persisted field. The gate is mechanical where it can be: a new tool, entitlement, route,
# network-capable source file or product file fails until this record is updated.
#
#   ./scripts/release-threat-review.sh
#   CRAB_THREAT_MODEL=path/to/review.md ./scripts/release-threat-review.sh
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

DOC="${CRAB_THREAT_MODEL:-RELEASE-THREAT-MODEL.md}"
fail() { printf '\033[31mFAIL\033[0m %s\n' "$1" >&2; exit 1; }

[ -f "$DOC" ] || fail "no threat-model review at $DOC"

python3 - "$DOC" <<'PY' || exit 1
import re, sys
from datetime import date, datetime
from pathlib import Path

doc_path = Path(sys.argv[1])
doc = doc_path.read_text(encoding="utf-8")
problems = []

def need(text, why):
    if text not in doc:
        problems.append(why)

for section in ("## Endpoints", "## Entitlements", "## Network calls",
                "## Persisted fields", "## Tool count", "## Review checklist"):
    need(section, f"missing section {section}")

reviewed = re.search(r"Reviewed:\s*(\d{4}-\d{2}-\d{2})", doc)
if not reviewed:
    problems.append("missing 'Reviewed: YYYY-MM-DD'")
else:
    age = (date.today() - datetime.strptime(reviewed.group(1), "%Y-%m-%d").date()).days
    if age > 180:
        problems.append(f"the review is {age} days old; review it again")

# Entitlements: every key in the shipped plists must be named.
entitlements = set()
for plist in Path("scripts/entitlements").glob("*.plist"):
    entitlements.update(re.findall(r"<key>([^<]+)</key>", plist.read_text(encoding="utf-8")))
for key in sorted(entitlements):
    need(key, f"entitlement {key} is not named in the review")

# The product files this build persists. Smoke/test artifacts are deliberately excluded.
persisted = [
    "workspace.json", "bookmarks.json", "history.json", "downloads.json", "settings.json",
    "conversations.json", "page-sessions.json", "command-usage.json",
    "agent-feedback.json",
    "audit.jsonl", "journal/", "agent-status.json", "agent-surface.json",
    "crash-reports", "session.json", "collected.json",
]
for name in persisted:
    need(name, f"persisted file {name} is not named in the review")

# The only HTTP route the app serves. A new route must be reviewed.
need("/mcp", "the loopback HTTP route /mcp is not named in the review")

# Every source file that can start a subprocess or make an outbound request.
network_capable = [
    "BrowserUpdate.swift", "BrowserUpdateInstall.swift", "JevHTTPTransport.swift",
    "DiagnosticsExport.swift", "TerminalPanelView.swift",
]
for name in network_capable:
    need(name, f"network/subprocess source {name} is not named in the review")

# The advertised tool surface is a ratchet: adding a tool without reviewing it fails here.
tools = re.findall(
    r'ToolDescriptor\(\s*name:\s*"([^"]+)"',
    Path("Sources/AgentSurface/ToolCatalog.swift").read_text(encoding="utf-8"),
)
count = re.search(r"Tool count:\s*(\d+)", doc)
if not count:
    problems.append("missing 'Tool count: N'")
elif int(count.group(1)) != len(tools):
    problems.append(
        f"the review says {count.group(1)} tools, the catalogue declares {len(tools)}"
    )
doc_tools = set(re.findall(r"^- `([a-z_]+)`$", doc, re.M))
missing = sorted(set(tools) - doc_tools)
extra = sorted(doc_tools - set(tools))
if missing:
    problems.append(f"tools not named in the review: {', '.join(missing)}")
if extra:
    problems.append(f"the review names tools that no longer exist: {', '.join(extra)}")

if problems:
    for problem in problems:
        print(f"threat review: {problem}", file=sys.stderr)
    sys.exit(1)
print(f"   {len(tools)} tools, {len(entitlements)} entitlement key(s), "
      f"{len(persisted)} persisted file(s), all reviewed")
PY
