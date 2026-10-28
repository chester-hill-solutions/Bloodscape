#!/usr/bin/env python3
"""Turn three blind critic reports into one comparable score.

    hillclimb/score.py <run_dir> --best hillclimb/runs/baseline --candidate hillclimb/runs/iter-1-after

`<run_dir>` is where the critic wrote `<viewport>.json` files (e.g. `hillclimb/scores/iter-1`), plus a
`mapping.json` the orchestrator wrote **before** seeing any scores:

    {"A": "baseline", "B": "iter-1-after"}

Keeping the arithmetic here rather than in prose is deliberate: the keep/revert decision is
mechanical, and a decision made by hand after reading a persuasive critique is not a hill-climb step.

Weights are read from the frozen rubric's table, hard-coded, and asserted against the documented
total so a typo cannot silently change the ruler.
"""

import argparse
import json
import os
import sys

WEIGHTS = {
    "task_clarity": 20,
    "visual_hierarchy": 15,
    "density_rhythm": 15,
    "state_coverage": 15,
    "accessibility": 15,
    "consistency": 10,
    "polish": 10,
}
THRESHOLD = 2.0


def weighted(scores):
    """Weight is a percentage of 100 and a score is 0–10, so the sum is divided by 10."""
    missing = set(WEIGHTS) - set(scores)
    if missing:
        raise SystemExit(f"critic report missing criteria: {sorted(missing)}")
    return sum(WEIGHTS[k] * float(scores[k]) for k in WEIGHTS) / 10


def main():
    assert sum(WEIGHTS.values()) == 100
    ap = argparse.ArgumentParser()
    ap.add_argument("scores_dir")
    ap.add_argument("--best", required=True, help="label of the current best run")
    ap.add_argument("--candidate", required=True, help="label of the candidate run")
    args = ap.parse_args()

    mapping_path = os.path.join(args.scores_dir, "mapping.json")
    mapping = json.load(open(mapping_path))
    if sorted(mapping.values()) != sorted([args.best, args.candidate]):
        raise SystemExit(f"mapping {mapping} does not match {args.best} / {args.candidate}")

    reports = []
    for name in sorted(os.listdir(args.scores_dir)):
        if not name.endswith(".json") or name in ("mapping.json", "decision.json"):
            continue
        report = json.load(open(os.path.join(args.scores_dir, name)))
        if "criteria" not in report:
            continue
        reports.append(report)
    if not reports:
        raise SystemExit("no critic reports found")

    per_label = {args.best: [], args.candidate: []}
    criterion_totals = {k: {"A": [], "B": []} for k in WEIGHTS}
    for report in reports:
        for letter in ("A", "B"):
            label = mapping[letter]
            scores = {k: v[letter] for k, v in report["criteria"].items()}
            per_label[label].append(weighted(scores))
            for k in WEIGHTS:
                criterion_totals[k][letter].append(float(scores[k]))

    def mean(xs):
        return sum(xs) / len(xs)

    best_score = mean(per_label[args.best])
    candidate_score = mean(per_label[args.candidate])
    delta = candidate_score - best_score
    verdict = "keep" if delta >= THRESHOLD else "revert"

    def letter(label):
        return "A" if mapping["A"] == label else "B"

    print(f"viewport scores ({len(reports)} critic reports)")
    for label in (args.best, args.candidate):
        print(f"  {label:<20} {mean(per_label[label]):6.2f}")
    print(f"\nrun score   {best_score:.2f} → {candidate_score:.2f}   Δ {delta:+.2f}")
    print(f"threshold   +{THRESHOLD:.1f}   verdict: {verdict.upper()}")

    print("\nper criterion (0–10, mean across viewports)")
    for k, w in WEIGHTS.items():
        a = mean(criterion_totals[k][letter(args.candidate)])
        b = mean(criterion_totals[k][letter(args.best)])
        print(f"  {k:<18} w={w:<3} {b:5.2f} → {a:5.2f}   Δ {a - b:+.2f}")

    for report in reports:
        better = report.get("better")
        why = (report.get("why") or "").strip().replace("\n", " ")
        print(f"\n[{report.get('viewport', '?')}] critic says {better}: {why}")

    json.dump(
        {
            "best": args.best,
            "candidate": args.candidate,
            "bestScore": round(best_score, 2),
            "candidateScore": round(candidate_score, 2),
            "delta": round(delta, 2),
            "verdict": verdict,
            "mapping": mapping,
            "viewports": {r.get("viewport", "?"): {
                "better": r.get("better"),
                "why": r.get("why"),
                "hardGateEvidence": r.get("hardGateEvidence", []),
            } for r in reports},
        },
        open(os.path.join(args.scores_dir, "decision.json"), "w"),
        indent=2,
        sort_keys=True,
    )
    return 0 if verdict == "keep" else 1


if __name__ == "__main__":
    sys.exit(main())
