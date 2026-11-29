#!/usr/bin/env python3
"""Ratchet the CDP boundary inside rust/crab-cef.

R10 makes CEF offscreen rendering the product path and deletes CDP from
`crab-cef`. Until that lands, the current call sites are pinned here: a new
`send_dev_tools_message`, `Input.dispatch*`, `Page.captureScreenshot` or
`Emulation.set*` fails CI, and deleting one is allowed (run with --update to
tighten the baseline).

The generated CEF bindings (`cef150.rs`) are not call sites and are ignored.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "rust" / "crab-cef" / "src"
BASELINE = ROOT / "scripts" / "cdp-boundary-baseline.json"

PATTERNS = (
    "send_dev_tools_message",
    "send_devtools",
    "Input.dispatch",
    "Page.captureScreenshot",
    "Emulation.set",
)


def scan() -> dict[str, dict[str, int]]:
    counts: dict[str, dict[str, int]] = {}
    for path in sorted(SOURCE.glob("*.rs")):
        if path.name == "cef150.rs":
            continue
        text = path.read_text(encoding="utf-8")
        for pattern in PATTERNS:
            found = text.count(pattern)
            if found:
                counts.setdefault(path.name, {})[pattern] = found
    return counts


def key(site: dict[str, int]) -> str:
    return ", ".join(f"{pattern}={count}" for pattern, count in sorted(site.items()))


def main() -> int:
    observed = scan()
    update = "--update" in sys.argv[1:]

    if update:
        BASELINE.write_text(f"{json.dumps(observed, indent=2, sort_keys=True)}\n", encoding="utf-8")
        print(f"cdp-boundary: wrote {BASELINE.relative_to(ROOT)}")
        return 0

    if not BASELINE.exists():
        print(
            f"cdp-boundary: {BASELINE.relative_to(ROOT)} is missing; "
            "adopt the current tree with --update",
            file=sys.stderr,
        )
        return 1

    allowed = json.loads(BASELINE.read_text(encoding="utf-8"))
    failures: list[str] = []

    for file, site in sorted(observed.items()):
        for pattern, count in sorted(site.items()):
            previous = allowed.get(file, {}).get(pattern, 0)
            if count > previous:
                failures.append(f"{file}: {pattern} {previous} -> {count}")
            elif count < previous:
                print(f"cdp-boundary: {file}: {pattern} shrank {previous} -> {count}; tighten with --update")

    for file, site in sorted(allowed.items()):
        for pattern, count in sorted(site.items()):
            if observed.get(file, {}).get(pattern, 0) == 0:
                print(f"cdp-boundary: {file}: {pattern} is gone; tighten with --update")

    if failures:
        print("cdp-boundary: new CDP in rust/crab-cef is not allowed:", file=sys.stderr)
        for failure in failures:
            print(f"  {failure}", file=sys.stderr)
        print("Use CEF's native OSR input/paint APIs, or amend R10 explicitly.", file=sys.stderr)
        return 1

    print(f"cdp-boundary: {len(observed)} file(s) pinned; no growth")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
