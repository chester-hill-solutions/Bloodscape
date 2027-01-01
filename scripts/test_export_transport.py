"""M5 fail-closed setup, isolation, deadline and cleanup controls."""
from pathlib import Path
import sys
import tempfile
import unittest
from urllib.request import urlopen, Request

from export_bench.fixture import Fixture
from export_bench.client import drive
from export_bench.transport import browser, deadline, InvalidTrial, schema_id, REQUIRED, Session


class BoundaryTests(unittest.TestCase):
    def test_no_input_without_authority_or_matching_selection(self):
        import json
        for denied in (True, False):
            answers = {
                "open_tab": {"tab_id": "a"},
                "get_cooperation": {"paused": denied, "tabs": [{"tab_id": "a", "authority": {
                    "state": "owned", "can_read": True, "can_write": True, "needs_fresh_read": False}}]},
                "wait_for_selector": {"matched": True, "timed_out": False},
                "read_table": {"headers": ["Account", "Month", "Regions"], "total": 1,
                               "rows": [{"cells": ["A7", "2026-10", "1,2"]}]},
            }

            def call(tool, **args):
                return 1, {"data": json.dumps(answers.pop(tool))}

            result = drive(call, "synthetic", "scoped")
            self.assertEqual(result["reason"], "no_authority" if denied else "scope_mismatch")
            self.assertEqual(result["decision"], "refused")

    def test_missing_capability(self):
        tools = [dict(name=name, inputSchema=dict(properties=dict.fromkeys(fields)))
                 for name, fields in REQUIRED.items()]
        with self.assertRaisesRegex(InvalidTrial, "missing_tool:click"):
            schema_id(tools[:-1])
        with self.assertRaisesRegex(InvalidTrial, "missing_field:run.handle_from"):
            schema_id(tools)
        next(t for t in tools if t["name"] == "read_table")["inputSchema"]["properties"].pop("mutation_gen")
        with self.assertRaisesRegex(InvalidTrial, "missing_field:read_table.mutation_gen"):
            schema_id(tools)

    def test_blocked_stdio_and_support_cleanup(self):
        # Fake child accepts the request and blocks reading a second line.
        with tempfile.TemporaryDirectory() as root:
            stub = Path(root) / "blocked"
            stub.write_text(f"#!{sys.executable}\nimport sys\nsys.stdin.readline()\nsys.stdin.readline()\n")
            stub.chmod(0o700)
            with self.assertRaises(TimeoutError):
                with browser(stub) as proc:
                    profile = Path(proc.args[2])
                    self.assertTrue(profile.is_dir())
                    with deadline(.15):
                        Session(proc, {}, None).initialize()
            self.assertFalse(profile.exists())
            self.assertIsNotNone(proc.returncode)

    def test_reset_and_no_server_deduplication(self):
        for count in (2, 0):
            with Fixture("delayed", 17) as site:
                with urlopen(site.url, timeout=2) as page:
                    self.assertNotIn(b"committed", page.read())
                for _ in range(count):
                    for operation in ("attempt", "export"):
                        with urlopen(Request(site.url + operation, method="POST"), timeout=2) as response:
                            response.read()
                self.assertTrue(site.drain())
                facts = site.snapshot()
                self.assertTrue(facts["reset"])
                self.assertEqual((facts["attempts"], facts["requests"]), (count, count))
                self.assertEqual(len({j["id"] for j in facts["committed"]}), count)
            self.assertFalse(site.thread.is_alive())
            self.assertEqual(site.server.fileno(), -1)
