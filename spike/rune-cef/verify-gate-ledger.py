#!/usr/bin/env python3
"""Offline integrity checks for the basic-browser validation ledger."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from collections import Counter
from pathlib import Path, PurePosixPath

STATUSES = {"Not run", "Partial", "Pass", "Fail", "Blocked"}
CHECKLIST_ID = re.compile(r"^- \[ \] \*\*([A-Z]+-\d+) —", re.MULTILINE)
SECRET_VALUE = re.compile(
    r"(?i)(?:api[_ -]?key|password|secret|token)\s*[:=]\s*[^\s,;]+"
    r"|bearer\s+[A-Za-z0-9._~+/=-]{12,}|-----BEGIN [^-]*PRIVATE KEY-----"
)


class LedgerError(ValueError):
    """A malformed, unsafe, or unsupported ledger entry."""


def checklist_ids(path: Path) -> list[str]:
    return CHECKLIST_ID.findall(path.read_text(encoding="utf-8"))


def safe_evidence_path(root: Path, value: object) -> Path:
    if not isinstance(value, str) or "\\" in value:
        raise LedgerError(f"unsafe evidence path: {value!r}")
    relative = PurePosixPath(value)
    if (
        relative.is_absolute()
        or relative.as_posix() != value
        or any(part in {"", ".", ".."} for part in relative.parts)
        or any(part.lower() == ".cache" for part in relative.parts)
        or len(relative.parts) != 3
        or relative.parts[:2] != ("spike", "rune-cef")
        or relative.suffix != ".json"
    ):
        raise LedgerError(f"unsafe evidence path: {value!r}")
    resolved_root = root.resolve()
    resolved = (root / Path(*relative.parts)).resolve()
    if not resolved.is_relative_to(resolved_root):
        raise LedgerError(f"evidence path escapes repository: {value}")
    if not resolved.is_file():
        raise LedgerError(f"evidence file is missing: {value}")
    return resolved


def _check_pass_evidence(case: dict, evidence: list[dict], root: Path) -> None:
    flag = f"full_{case['id'].replace('-', '_')}_passed"
    for item in evidence:
        path = safe_evidence_path(root, item["path"])
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise LedgerError(f"Pass evidence is not JSON: {item['path']}") from exc
        if isinstance(payload, dict) and payload.get(flag) is True:
            return
    raise LedgerError(f"{case['id']}: Pass requires evidence field {flag}=true")


def validate(root: Path, ledger_path: Path, checklist_path: Path) -> tuple[Counter, list[dict]]:
    try:
        ledger = json.loads(ledger_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise LedgerError(f"cannot read ledger: {exc}") from exc
    if not isinstance(ledger, dict) or set(ledger) != {"schema_version", "checklist", "cases"}:
        raise LedgerError("ledger must contain exactly schema_version, checklist, and cases")
    if ledger["schema_version"] != 1:
        raise LedgerError("unsupported schema_version (expected 1)")
    if ledger["checklist"] != ".plan/basic-browser-validation.md":
        raise LedgerError("ledger checklist must be .plan/basic-browser-validation.md")
    expected = checklist_ids(checklist_path)
    if len(expected) != 75 or len(expected) != len(set(expected)):
        raise LedgerError(f"checklist must define 75 unique required IDs; found {len(expected)}")
    cases = ledger["cases"]
    if not isinstance(cases, list):
        raise LedgerError("cases must be a list")

    ids = [case.get("id") if isinstance(case, dict) else None for case in cases]
    if any(not isinstance(case_id, str) for case_id in ids):
        raise LedgerError("every case must have a string ID")
    duplicates = sorted({case_id for case_id in ids if ids.count(case_id) > 1})
    unknown = sorted({case_id for case_id in ids if case_id not in expected})
    missing = [case_id for case_id in expected if case_id not in ids]
    if duplicates or unknown or missing:
        details = []
        if missing:
            details.append("missing: " + ", ".join(missing))
        if duplicates:
            details.append("duplicate: " + ", ".join(map(str, duplicates)))
        if unknown:
            details.append("unknown: " + ", ".join(map(str, unknown)))
        raise LedgerError("case ID mismatch (" + "; ".join(details) + ")")
    if ids != expected:
        raise LedgerError("cases must be in checklist order")

    counts: Counter = Counter()
    for case in cases:
        case_id = case["id"]
        if set(case) != {"id", "status", "gap", "evidence"}:
            raise LedgerError(f"{case_id}: expected exactly id, status, gap, evidence")
        status, gap, evidence = case["status"], case["gap"], case["evidence"]
        if not isinstance(status, str) or status not in STATUSES:
            raise LedgerError(f"{case_id}: invalid status {status!r}")
        if not isinstance(gap, list) or any(not isinstance(item, str) or not item for item in gap):
            raise LedgerError(f"{case_id}: gap must be a list of non-empty strings")
        if any(SECRET_VALUE.search(item) for item in gap):
            raise LedgerError(f"{case_id}: possible secret in gap text")
        if not isinstance(evidence, list):
            raise LedgerError(f"{case_id}: evidence must be a list")
        if status in {"Not run", "Partial", "Blocked", "Fail"} and not gap:
            raise LedgerError(f"{case_id}: {status} requires a recorded gap")
        if status == "Pass" and (gap or not evidence):
            raise LedgerError(f"{case_id}: Pass requires no gap and at least one evidence file")

        seen_paths = set()
        for item in evidence:
            if not isinstance(item, dict) or set(item) != {"path", "sha256"}:
                raise LedgerError(f"{case_id}: each evidence entry needs exactly path and sha256")
            path_string, digest = item["path"], item["sha256"]
            path = safe_evidence_path(root, path_string)
            if path_string in seen_paths:
                raise LedgerError(f"{case_id}: duplicate evidence path {path_string}")
            seen_paths.add(path_string)
            try:
                json.loads(path.read_text(encoding="utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise LedgerError(f"{case_id}: evidence is not JSON: {path_string}") from exc
            if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise LedgerError(f"{case_id}: invalid SHA-256 for {path_string}")
            actual = hashlib.sha256(path.read_bytes()).hexdigest()
            if actual != digest:
                raise LedgerError(f"{case_id}: evidence hash mismatch for {path_string}")
        if status == "Pass":
            _check_pass_evidence(case, evidence, root)
        counts[status] += 1
    return counts, cases


def main(argv: list[str] | None = None) -> int:
    script_dir = Path(__file__).resolve().parent
    root = script_dir.parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="check ledger integrity (offline)")
    parser.add_argument("--root", type=Path, default=root, help=argparse.SUPPRESS)
    parser.add_argument("--ledger", type=Path, default=script_dir / "gate-ledger.json")
    parser.add_argument(
        "--checklist", type=Path, default=root / ".plan/basic-browser-validation.md"
    )
    args = parser.parse_args(argv)
    try:
        counts, cases = validate(args.root, args.ledger, args.checklist)
    except (LedgerError, OSError) as exc:
        print(f"ledger check failed: {exc}", file=sys.stderr)
        return 1
    print("Gate ledger: 75 checklist IDs validated")
    for status in ("Pass", "Partial", "Not run", "Fail", "Blocked"):
        print(f"{status}: {counts[status]}")
    gaps = [case for case in cases if case["status"] != "Pass"]
    if gaps:
        print("\nOpen gaps:")
        for case in gaps:
            print(f"- {case['id']} [{case['status']}]: {'; '.join(case['gap'])}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
