"""Focused negative controls for the offline 75-case gate ledger verifier."""

import copy
import hashlib
import importlib.util
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path


MODULE_PATH = Path(__file__).with_name("verify-gate-ledger.py")
SPEC = importlib.util.spec_from_file_location("verify_gate_ledger", MODULE_PATH)
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)


class GateLedgerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.checklist = self.root / ".plan/basic-browser-validation.md"
        self.checklist.parent.mkdir(parents=True)
        self.ids = [f"CASE-{number:02}" for number in range(1, 76)]
        self.checklist.write_text(
            "\n".join(f"- [ ] **{case_id} — case**" for case_id in self.ids),
            encoding="utf-8",
        )
        evidence = self.root / "spike/rune-cef/bv01-sample.json"
        evidence.parent.mkdir(parents=True)
        evidence.write_text('{"bounded": true}\n', encoding="utf-8")
        self.evidence = {
            "path": "spike/rune-cef/bv01-sample.json",
            "sha256": hashlib.sha256(evidence.read_bytes()).hexdigest(),
        }
        self.ledger_path = self.root / "gate-ledger.json"
        self.ledger = {
            "schema_version": 1,
            "checklist": ".plan/basic-browser-validation.md",
            "cases": [
                {
                    "id": case_id,
                    "status": "Partial" if index == 0 else "Not run",
                    "gap": ["bounded evidence; full case remains open"]
                    if index == 0
                    else ["not exercised"],
                    "evidence": [dict(self.evidence)] if index == 0 else [],
                }
                for index, case_id in enumerate(self.ids)
            ],
        }
        self.original_ledger = copy.deepcopy(self.ledger)
        self.write_ledger()

    def write_ledger(self):
        self.ledger_path.write_text(json.dumps(self.ledger), encoding="utf-8")

    def check(self):
        return verifier.validate(self.root, self.ledger_path, self.checklist)

    def test_valid_complete_inventory(self):
        counts, cases = self.check()
        self.assertEqual(len(cases), 75)
        self.assertEqual(counts["Partial"], 1)
        self.assertEqual(counts["Not run"], 74)

    def test_top_level_non_bv_json_evidence_is_accepted(self):
        for filename in ("swift-baseline.json", "capture.json"):
            with self.subTest(filename=filename):
                self.ledger = copy.deepcopy(self.original_ledger)
                evidence_path = self.root / "spike/rune-cef" / filename
                evidence_path.write_text('{"receipt": true}\n', encoding="utf-8")
                self.ledger["cases"][0]["evidence"] = [
                    {
                        "path": f"spike/rune-cef/{filename}",
                        "sha256": hashlib.sha256(evidence_path.read_bytes()).hexdigest(),
                    }
                ]
                self.write_ledger()
                self.check()

    def test_checked_in_ledger_and_cli(self):
        repo_root = MODULE_PATH.parents[2]
        output = io.StringIO()
        with redirect_stdout(output), redirect_stderr(io.StringIO()):
            result = verifier.main(
                [
                    "--check",
                    "--root",
                    str(repo_root),
                    "--ledger",
                    str(repo_root / "spike/rune-cef/gate-ledger.json"),
                    "--checklist",
                    str(repo_root / ".plan/basic-browser-validation.md"),
                ]
            )
        self.assertEqual(result, 0)
        self.assertIn("Pass: 0", output.getvalue())
        self.assertIn("Partial: 44", output.getvalue())
        self.assertIn("Not run: 31", output.getvalue())

    def test_auth_profile_gaps_reflect_rendered_optout_and_open_live_coverage(self):
        repo_root = MODULE_PATH.parents[2]
        ledger = json.loads(
            (repo_root / "spike/rune-cef/gate-ledger.json").read_text(encoding="utf-8")
        )
        cases = {case["id"]: case for case in ledger["cases"]}
        expected_hash = "5d0039e720d37a41980168b3e0788f2f91dbbdc1ddbe8eda42a4a78bf9608d48"
        for case_id in ("AUTH-03", "AUTH-04"):
            with self.subTest(case_id=case_id):
                case = cases[case_id]
                gap = " ".join(case["gap"]).lower()
                self.assertEqual(case["status"], "Partial")
                self.assertNotIn("options.profile = .incognito()", gap)
                evidence = [
                    item
                    for item in case["evidence"]
                    if item["path"] == "spike/rune-cef/vg16-optout-scrub-live-validation.json"
                ]
                self.assertEqual(len(evidence), 1)
                self.assertEqual(evidence[0]["sha256"], expected_hash)
                for phrase in (
                    "deferred-attach paint defect is fixed and verified",
                    "durable cookie",
                    "isolated-pair",
                    "incognito",
                ):
                    self.assertIn(phrase, gap)
                if case_id == "AUTH-03":
                    self.assertIn("store-level opt-out deleted only the session cookie", gap)
                    self.assertIn("not reproduced under clean-shutdown timing", gap)
                    self.assertIn("shutdown hung twice interactively", gap)
                    self.assertIn("localstorage", gap)
                    self.assertTrue(any(item["path"] == "spike/rune-cef/vg16-session-cookie-persistence-retest.json" for item in case["evidence"]))
                elif case_id == "AUTH-04":
                    self.assertIn("opt-in was restored on two controlled relaunches", gap)
                    self.assertIn("not reproduced with clean-shutdown timing", gap)
                    self.assertIn("localstorage", gap)
                else:
                    self.assertIn("bv-68 observed left/right session separation", gap)

    def test_mac_01_gap_distinguishes_host_tests_from_live_acceptance(self):
        repo_root = MODULE_PATH.parents[2]
        ledger = json.loads(
            (repo_root / "spike/rune-cef/gate-ledger.json").read_text(encoding="utf-8")
        )
        mac_01 = next(case for case in ledger["cases"] if case["id"] == "MAC-01")
        self.assertEqual(mac_01["status"], "Partial")
        self.assertEqual(
            mac_01["gap"],
            [
                "Isolated result bridge and stale-identifier checks have focused host tests; BV-69 observed live final Find counts 3, 1, and 0. Pane-specific stop/AX action after pane switch and renderer-restart identifier behavior remain open."
            ],
        )

    def test_build_receipts_cannot_promote_set_01(self):
        repo_root = MODULE_PATH.parents[2]
        for filename in (
            "swift-baseline-20261112.json",
            "cef150-v1-candidate-build.json",
            "cef150-vg16-candidate-build.json",
        ):
            with self.subTest(filename=filename):
                source_ledger = json.loads(
                    (repo_root / "spike/rune-cef/gate-ledger.json").read_text(encoding="utf-8")
                )
                set_01 = source_ledger["cases"][0]
                receipt = repo_root / "spike/rune-cef" / filename
                set_01.update(
                    status="Pass",
                    gap=[],
                    evidence=[
                        {
                            "path": f"spike/rune-cef/{filename}",
                            "sha256": hashlib.sha256(receipt.read_bytes()).hexdigest(),
                        }
                    ],
                )
                self.ledger_path.write_text(json.dumps(source_ledger), encoding="utf-8")
                with self.assertRaisesRegex(verifier.LedgerError, "full_SET_01_passed=true"):
                    verifier.validate(
                        repo_root,
                        self.ledger_path,
                        repo_root / ".plan/basic-browser-validation.md",
                    )

    def test_negative_controls(self):
        controls = (
            ("missing ID", lambda: self.ledger["cases"].pop(), "missing: CASE-75"),
            (
                "duplicate and unknown ID",
                lambda: self.ledger["cases"].__setitem__(
                    1, dict(self.ledger["cases"][0], id="ALIEN-99")
                ),
                "unknown: ALIEN-99",
            ),
            (
                "duplicate ID",
                lambda: self.ledger["cases"].__setitem__(1, dict(self.ledger["cases"][0])),
                "duplicate: CASE-01",
            ),
            (
                "invalid status",
                lambda: self.ledger["cases"][0].__setitem__("status", "Mostly pass"),
                "invalid status",
            ),
            (
                "absent evidence file",
                lambda: self.ledger["cases"][0]["evidence"][0].__setitem__(
                    "path", "spike/rune-cef/bv-missing.json"
                ),
                "evidence file is missing",
            ),
            (
                "Partial promoted to Pass",
                lambda: self.ledger["cases"][0].__setitem__("status", "Pass"),
                "Pass requires no gap",
            ),
            (
                "Blocked promoted to Pass",
                lambda: self.ledger["cases"][0].update(
                    status="Blocked", gap=["blocked by missing environment"]
                ) or self.ledger["cases"][0].__setitem__("status", "Pass"),
                "Pass requires no gap",
            ),
        )
        for label, mutate, message in controls:
            with self.subTest(control=label):
                self.ledger = copy.deepcopy(self.original_ledger)
                mutate()
                self.write_ledger()
                with self.assertRaisesRegex(verifier.LedgerError, message):
                    self.check()

    def test_pass_requires_case_complete_evidence_flag(self):
        case = self.ledger["cases"][0]
        case.update(status="Pass", gap=[])
        self.write_ledger()
        with self.assertRaisesRegex(verifier.LedgerError, "full_CASE_01_passed=true"):
            self.check()

    def test_unsafe_cache_reference_is_rejected(self):
        self.ledger["cases"][0]["evidence"][0]["path"] = (
            "spike/rune-cef/.cache/bv01-sample.json"
        )
        self.write_ledger()
        with self.assertRaisesRegex(verifier.LedgerError, "unsafe evidence path"):
            self.check()


if __name__ == "__main__":
    unittest.main()
