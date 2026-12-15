"""Unit checks for the Agentic UAT runner; no app or socket needed."""

import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("agentic-uat.py")
SPEC = importlib.util.spec_from_file_location("agentic_uat", SCRIPT)
uat = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(uat)


class PathAndMatcherTests(unittest.TestCase):
    def test_dotted_paths_walk_dicts_and_lists(self):
        snapshot = {"tabs": [{"active": True}, {"active": False}], "notice": "saved"}
        self.assertIs(uat.at(snapshot, "tabs.0.active"), True)
        self.assertIs(uat.at(snapshot, "tabs.1.active"), False)
        self.assertIs(uat.at(snapshot, "tabs.2.active"), uat.MISSING)
        self.assertIs(uat.at(snapshot, "missing.key"), uat.MISSING)
        self.assertIs(uat.at(snapshot, "notice.extra"), uat.MISSING)

    def test_matchers_cover_value_contains_length_and_existence(self):
        self.assertTrue(uat.matches(True, True))
        self.assertFalse(uat.matches(False, True))
        self.assertTrue(uat.matches("Bookmark saved", {"contains": "saved"}))
        self.assertTrue(uat.matches(["a", "b"], {"length": 2}))
        self.assertTrue(uat.matches(["a", "b"], {"gte": 2}))
        self.assertFalse(uat.matches(["a"], {"gte": 2}))
        self.assertTrue(uat.matches("x", {"exists": True}))
        self.assertFalse(uat.matches(None, {"exists": True}))
        self.assertFalse(uat.matches(uat.MISSING, {"exists": True}))

    def test_payload_merges_op_and_args(self):
        self.assertEqual(
            uat.payload({"op": "split", "args": {"axis": "column"}}),
            {"op": "split", "axis": "column"},
        )

    def test_args_can_use_a_value_from_the_previous_reply(self):
        self.assertEqual(
            uat.payload(
                {"op": "select_tab", "args": {"item": {"from": "tabs.0.id"}}},
                {"tabs": [{"id": "si_1"}]},
            ),
            {"op": "select_tab", "item": "si_1"},
        )

    def test_a_missing_capture_is_a_named_error(self):
        with self.assertRaises(KeyError):
            uat.payload(
                {"op": "select_tab", "args": {"item": {"from": "tabs.9.id"}}},
                {"tabs": []},
            )


class ScenarioTests(unittest.TestCase):
    def test_invalid_scenarios_are_named(self):
        for scenario in ({}, {"steps": []}, {"steps": [{}]}):
            with self.assertRaises(ValueError):
                uat.validate(scenario)

    def test_a_passing_scenario_records_checks_and_evidence(self):
        scenario = {
            "name": "smoke",
            "steps": [{"op": "state", "expect": {"ok": True, "tabs": {"gte": 1}}}],
        }
        evidence = uat.run(scenario, lambda body: {"ok": True, "tabs": [{"id": "a"}]})
        self.assertTrue(evidence["ok"])
        self.assertEqual(evidence["scenario"], "smoke")
        step = evidence["steps"][0]
        self.assertTrue(step["ok"])
        self.assertEqual([check["path"] for check in step["checks"]], ["ok", "tabs"])
        self.assertIn("started_at", evidence)
        self.assertIn("finished_at", evidence)

    def test_a_failing_expectation_fails_the_scenario(self):
        evidence = uat.run(
            {"steps": [{"op": "state", "expect": {"ok": True}}]},
            lambda body: {"ok": False},
        )
        self.assertFalse(evidence["ok"])
        self.assertFalse(evidence["steps"][0]["ok"])

    def test_wait_for_polls_until_the_state_is_observed(self):
        calls = {"count": 0}

        def request(body):
            calls["count"] += 1
            return {"ok": True, "ready": calls["count"] >= 3}

        evidence = uat.run(
            {"steps": [{"op": "state", "wait_for": {"ready": True}, "timeout": 1.0}]},
            request,
            poll=0.001,
        )
        self.assertTrue(evidence["ok"])
        self.assertEqual(evidence["steps"][0]["attempts"], 3)

    def test_a_scenario_can_select_a_tab_captured_from_the_last_reply(self):
        seen = []

        def request(body):
            seen.append(body)
            if body["op"] == "state":
                return {
                    "ok": True,
                    "tabs": [
                        {"id": "si_1", "active": False},
                        {"id": "si_2", "active": True},
                    ],
                }
            return {
                "ok": True,
                "tabs": [
                    {"id": "si_1", "active": True},
                    {"id": "si_2", "active": False},
                ],
            }

        evidence = uat.run(
            {
                "steps": [
                    {"op": "state"},
                    {
                        "op": "select_tab",
                        "args": {"item": {"from": "tabs.0.id"}},
                        "expect": {"tabs.0.active": True},
                    },
                ]
            },
            request,
        )
        self.assertTrue(evidence["ok"])
        self.assertEqual(seen[1]["item"], "si_1")

    def test_a_missing_capture_fails_the_step_with_evidence(self):
        evidence = uat.run(
            {
                "steps": [
                    {"op": "state"},
                    {"op": "select_tab", "args": {"item": {"from": "tabs.9.id"}}},
                ]
            },
            lambda body: {"ok": True, "tabs": []},
        )
        self.assertFalse(evidence["ok"])
        self.assertIn("no value captured", evidence["steps"][1]["reply"]["error"])

    def test_a_socket_error_becomes_a_failed_check(self):
        def request(body):
            raise OSError("no socket")

        evidence = uat.run({"steps": [{"op": "state", "expect": {"ok": True}}]}, request)
        self.assertFalse(evidence["ok"])
        self.assertEqual(evidence["steps"][0]["reply"]["error"], "no socket")


if __name__ == "__main__":
    unittest.main()
