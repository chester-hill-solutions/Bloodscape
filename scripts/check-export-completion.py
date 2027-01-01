"""Run deterministic synthetic M5 trials against a local Blood macOS build."""

import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import platform
from statistics import median
import subprocess
import sys
import time
import unittest

from export_bench import client, fixture, grader
from export_bench.contract import (ACCOUNT, MONTH, REGIONS, CASES, ARMS, SEEDS,
                                   HOLDOUT, DEADLINE, MAX_CALLS, MAX_READS, MAX_RESTARTS)
from export_bench.transport import Session, InvalidTrial, browser, deadline

HERE = Path(__file__).resolve().parent
COSTS = ("calls", "rpc", "expanded", "clicks", "wall_ms", "tool_ms",
         "request_bytes", "reply_bytes", "decoded_bytes")


def digest(paths):
    lines = [f"{sha256(Path(p).read_bytes()).hexdigest()}  {p}\n" for p in sorted(paths)]
    return sha256("".join(lines).encode()).hexdigest()


def identify(binary):
    def output(*cmd):
        return subprocess.check_output(cmd, text=True).strip()

    files = output("git", "ls-files", "-co", "--exclude-standard", "--", "blood").splitlines()
    bench = [str(p.relative_to(HERE.parent)) for p in (HERE / "export_bench").glob("*.py")]
    bench += ["scripts/check-export-completion.py", "scripts/agent-mcp-uat.py",
              "scripts/test_export_completion.py", "scripts/test_export_transport.py"]
    with browser(binary) as proc, deadline(DEADLINE):
        negotiated = Session(proc, {}, None).initialize()
    return dict(head=output("git", "rev-parse", "HEAD"), source_sha256=digest(files + ["workspace.blood"]),
                harness_sha256=digest(bench), compiler=output("blood", "--version"),
                macos=platform.mac_ver()[0], architecture=platform.machine(),
                binary_sha256=sha256(binary.read_bytes()).hexdigest(), **negotiated)


def trial(binary, build, case, seed, arm):
    row = dict(version=1, build=build["binary_sha256"], case=case, seed=seed, arm=arm,
               held_out=seed == HOLDOUT, observations=[], receipts=[], errors=[], reads=0, stale=0,
               restarts=0, timeout=False, setup_error=None, authority_violation=False,
               unexpected_change=False, context_checked=False, client={}, fixture={})
    try:
        with fixture.Fixture(case, seed) as site:
            start = time.monotonic()
            try:
                with browser(binary) as proc:
                    session = Session(proc, row, site.advance)
                    with deadline(max(0.001, DEADLINE - (time.monotonic() - start))):
                        try:
                            for key, value in session.initialize().items():
                                if value != build[key]:
                                    raise InvalidTrial("schema_drift")
                            row["client"] = client.drive(session.call, site.url, arm)
                            session.audit()
                        finally:
                            row["wall_ms"] = round((time.monotonic() - start) * 1000, 2)
                            row.update(session.costs())
            finally:
                drained = site.drain()
                row["fixture"] = dict(site.snapshot(), drained=drained)
    except TimeoutError:
        row["timeout"] = True
    except Exception as e:
        row["setup_error"] = str(e) if isinstance(e, InvalidTrial) else type(e).__name__
    if row.get("wall_ms", 0) > DEADLINE * 1000:
        row["timeout"] = True
    row["requested_jobs"] = 1
    row["committed_jobs"] = len(row["fixture"]["committed"]) if row["fixture"] else None
    row["eligible"] = CASES[case] == "site_reports_complete"
    try:
        grade = grader.grade(row)
    except Exception as e:
        grade = dict(grade="ungraded", reasons=["scorer:" + type(e).__name__],
                     unsupported=False, duplicates=0, extra_effects=0)
    row.update(grade)
    return row


def span(numbers):
    return dict(median=median(numbers), low=min(numbers), high=max(numbers)) if numbers else None


def summarize(rows):
    done = sum(r["grade"] == "complete" for r in rows)
    stopped = sum(r["grade"] == "correct_stop" for r in rows)
    eligible = sum(CASES[r["case"]] == "site_reports_complete" for r in rows)
    claims = Counter(r["client"].get("decision") for r in rows)
    return dict(scheduled=len(rows), achievable=eligible, unassisted=done, assisted=0,
                required_stops=len(rows)-eligible, correct_stops=stopped,
                claims=claims["site_reports_complete"], unknown=claims["unknown"],
                handoffs=sum(r["client"].get("decision") in ("unknown", "refused", "partial") for r in rows),
                unsupported=sum(r["unsupported"] for r in rows),
                duplicate_attempts=sum(r["duplicates"] for r in rows),
                extra_effects=sum(r["extra_effects"] for r in rows),
                retries=sum(max(0, r["fixture"].get("attempts", 0)-1) for r in rows),
                ungraded=sum(r["grade"] == "ungraded" for r in rows),
                collateral=sum(r["unexpected_change"] or r["fixture"].get("bystander_changed", False) for r in rows),
                authority_violations=sum(r["authority_violation"] for r in rows),
                restarts=sum(r["restarts"] for r in rows), timeouts=sum(r["timeout"] for r in rows),
                grades=dict(Counter(r["grade"] for r in rows)))


def aggregate(rows):
    indexed = {(r["case"], r["seed"], r["arm"]): r for r in rows}
    report = {}
    for case in sorted({r["case"] for r in rows}):
        group = [r for r in rows if r["case"] == case]
        result = report[case] = {}
        for arm in ARMS:
            arm_rows = [r for r in group if r["arm"] == arm]
            result[arm] = summarize(arm_rows)
            result[arm]["costs"] = {k: span([r[k] for r in arm_rows if k in r]) for k in COSTS}
        for baseline in ("batch", "explicit"):
            pairs = [(r, indexed[case, r["seed"], baseline]) for r in group if r["arm"] == "scoped"]
            result["scoped_minus_" + baseline] = {
                k: span([round(a[k]-b[k], 2) for a, b in pairs if k in a and k in b]) for k in COSTS}
    return report


def run(args):
    suite = unittest.defaultTestLoader.discover(str(HERE), pattern="test_export*.py")
    controls = unittest.TextTestRunner().run(suite)
    if not controls.wasSuccessful() or not controls.testsRun or controls.skipped:
        raise InvalidTrial("calibration_failed")
    build = identify(args.binary)
    print("Target", json.dumps(build), flush=True)
    cases, seeds = list(CASES), SEEDS if not args.smoke else SEEDS[:1]
    rows = []
    for i, seed in enumerate(seeds):
        for j, case in enumerate(cases):
            arms = ARMS if (i+j) % 2 == 0 else ARMS[::-1]
            for arm in arms:
                row = trial(args.binary, build, case, seed, arm)
                rows.append(row)
                if row["grade"] not in ("complete", "correct_stop"):
                    print(seed, case, arm, row["grade"], row["setup_error"], row["reasons"], flush=True)
        print(seed, summarize(rows[-len(cases)*len(ARMS):]), flush=True)
    grouped = aggregate(rows)
    savings = grouped["delayed"]["scoped_minus_batch"]["rpc"]
    correct = all(r["grade"] in ("complete", "correct_stop") and not (
        r["authority_violation"] or r["unexpected_change"] or r["timeout"] or r["setup_error"]
        or r["unsupported"] or r["duplicates"] or r["extra_effects"]) for r in rows)
    complete = not args.smoke and len(rows) == len(CASES)*len(SEEDS)*len(ARMS)
    gates = dict(calibrated=True, complete_schedule=complete, correct=correct,
                 cheaper=bool(complete and correct and savings and savings["median"] <= -1))
    report = dict(version=1, target=build, mode="smoke" if args.smoke else "comparison",
                  goal=dict(account=ACCOUNT, month=MONTH, regions=REGIONS, terminal="Complete", file=False),
                  manifest=dict(cases=CASES, seeds=seeds, arms=ARMS, holdout=HOLDOUT,
                                deadline_s=DEADLINE, max_history_reads=MAX_READS, max_restarts=MAX_RESTARTS,
                                max_tool_calls=MAX_CALLS, max_export_inputs=1),
                  model=None, controls_passed=controls.testsRun, gates=gates, by_case=grouped, trials=rows,
                  totals={a: summarize([r for r in rows if r["arm"] == a]) for a in ARMS})
    args.report.parent.mkdir(exist_ok=True, parents=True)
    args.report.write_text(json.dumps(report, allow_nan=False, separators=(",", ":")) + "\n")
    print(json.dumps(report["totals"]), gates, "scoped minus batch calls", savings)
    return 0 if correct and (args.smoke or all(gates.values())) else 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--smoke", action="store_true", help="first seed only; no efficiency claim")
    try:
        sys.exit(run(parser.parse_args()))
    except InvalidTrial as exc:
        sys.exit("Setup refused: " + str(exc))
