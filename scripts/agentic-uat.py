#!/usr/bin/env python3
"""Run an Agentic UAT scenario against a running CrabScape shell.

A scenario is JSON: a name and a list of steps. Each step sends one
shell-control op (the same payload scripts/shell-control.py sends) and checks
the reply snapshot against an `expect` map. To wait for asynchronous work,
add a separate `state` step with `wait_for`. Only state reads can repeat.
Arguments, `expect` and `wait_for` can capture values from the previous reply.

  agentic-uat.py --support /tmp/x --scenario uat/shell-smoke.json --evidence out.json

Matchers, by example:

  "active_tab": {"from": "tabs.0.id"}   exact value captured from prior reply
  "notice": {"contains": "saved"}        substring (str, list or dict)
  "approvals": {"length": 1}             sized value has this length
  "agent_activity": {"exists": true}     present and not null
  "panes": {"gte": 2}                    sized value is at least n long

Exit code 0 only when every step passes. The evidence file keeps each reply
and the pass/fail of every check, so a failure is a receipt, not a retelling.
"""

import argparse
import importlib.util
import json
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

MISSING = object()
POLL_SECONDS = 0.2


def load_shell_control():
    """Import the sibling shell-control.py, hyphen and all."""
    spec = importlib.util.spec_from_file_location(
        "shell_control", Path(__file__).with_name("shell-control.py")
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def at(snapshot, path):
    """Walk a dotted path through dicts and lists; MISSING when it is absent."""
    value = snapshot
    for part in path.split("."):
        if isinstance(value, dict):
            if part not in value:
                return MISSING
            value = value[part]
        elif isinstance(value, list):
            try:
                value = value[int(part)]
            except (ValueError, IndexError):
                return MISSING
        else:
            return MISSING
    return value


def matches(actual, expected):
    if isinstance(expected, dict):
        if "exists" in expected:
            present = actual is not MISSING and actual is not None
            return present == expected["exists"]
        if "contains" in expected:
            return actual is not MISSING and expected["contains"] in actual
        if "length" in expected:
            return (
                actual is not MISSING
                and hasattr(actual, "__len__")
                and len(actual) == expected["length"]
            )
        if "gte" in expected:
            return (
                actual is not MISSING
                and hasattr(actual, "__len__")
                and len(actual) >= expected["gte"]
            )
    return actual is not MISSING and actual == expected


def check(snapshot, expect):
    """Turn an expectation map into named, evidenced checks."""
    checks = []
    for path, expected in expect.items():
        actual = at(snapshot, path)
        checks.append(
            {
                "path": path,
                "expected": expected,
                "actual": None if actual is MISSING else actual,
                "ok": matches(actual, expected),
            }
        )
    return checks


def resolve(values, observed, *, expectations=False):
    """Bind references once, before sending the command or checking replies."""
    result = {}
    for key, value in values.items():
        if isinstance(value, dict) and "from" in value:
            path = value["from"]
            if set(value) != {"from"} or not isinstance(path, str) or not path:
                raise ValueError("invalid capture reference")
            value = at(observed or {}, path)
            if value is MISSING or value is None:
                raise KeyError(path)
            # A captured object must never introduce a matcher from a reply.
            if expectations and isinstance(value, (dict, list)):
                raise ValueError(f"expected a scalar at {path}")
        result[key] = value
    return result


def payload(step, observed=None):
    """Build the control payload from the last reply."""
    return {"op": step["op"], **resolve(step.get("args", {}), observed)}


def validate(scenario):
    if not isinstance(scenario, dict):
        raise ValueError("a scenario must be a JSON object")
    steps = scenario.get("steps")
    if not isinstance(steps, list) or not steps:
        raise ValueError("a scenario needs a non-empty steps list")
    for index, step in enumerate(steps):
        if not isinstance(step, dict) or not isinstance(step.get("op"), str):
            raise ValueError(f"step {index} needs an op")
        args = step.get("args", {})
        if not isinstance(args, dict) or "op" in args:
            raise ValueError(f"step {index} args must be an object without op")
        if "expect" in step and not isinstance(step["expect"], dict):
            raise ValueError(f"step {index} expect must be an object")
        if "wait_for" in step and not isinstance(step["wait_for"], dict):
            raise ValueError(f"step {index} wait_for must be an object")
        if step.get("wait_for") and step["op"] != "state":
            raise ValueError(f"step {index}: put wait_for on a separate state step")
    return scenario


def run(scenario, request, timeout=10.0, poll=POLL_SECONDS):
    """Drive one scenario; request(payload) -> snapshot dict."""
    validate(scenario)
    evidence = {
        "scenario": scenario.get("name", "unnamed"),
        "started_at": datetime.now(timezone.utc).isoformat(),
        "ok": True,
        "steps": [],
    }
    observed = {}
    for step in scenario["steps"]:
        try:
            body = payload(step, observed)
            expect = resolve(step.get("expect", {}), observed, expectations=True)
            wait_for = resolve(step.get("wait_for", {}), observed, expectations=True)
        except (KeyError, ValueError) as error:
            message = (
                f"no value captured at {error.args[0]}"
                if isinstance(error, KeyError)
                else str(error)
            )
            evidence["steps"].append(
                {
                    "op": step["op"],
                    "payload": {"op": step["op"]},
                    "attempts": 0,
                    "reply": {"ok": False, "error": message},
                    "checks": [],
                    "ok": False,
                }
            )
            evidence["ok"] = False
            continue
        deadline = time.monotonic() + step.get("timeout", timeout)
        attempts = 0
        while True:
            attempts += 1
            try:
                reply = request(body)
            except OSError as error:
                reply = {"ok": False, "error": str(error)}
            wait_checks = check(reply, wait_for)
            wait_done = all(item["ok"] for item in wait_checks)
            if wait_done or time.monotonic() >= deadline:
                break
            time.sleep(poll)
        observed = reply
        checks = check(reply, expect) + wait_checks
        ok = all(item["ok"] for item in checks)
        evidence["steps"].append(
            {
                "op": step["op"],
                "payload": body,
                "attempts": attempts,
                "reply": reply,
                "checks": checks,
                "ok": ok,
            }
        )
        evidence["ok"] = evidence["ok"] and ok
    evidence["finished_at"] = datetime.now(timezone.utc).isoformat()
    return evidence


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--support", type=Path, required=True)
    parser.add_argument("--scenario", type=Path, required=True)
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--timeout", type=float, default=10.0)
    parser.add_argument("--poll", type=float, default=POLL_SECONDS)
    namespace = parser.parse_args()

    scenario = json.loads(namespace.scenario.read_text(encoding="utf-8"))
    control = load_shell_control()
    socket_path = namespace.support / "shell-control.sock"

    def request(body):
        return control.request(socket_path, body)

    evidence = run(scenario, request, namespace.timeout, namespace.poll)
    if namespace.evidence:
        namespace.evidence.write_text(
            json.dumps(evidence, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
    failed = [index for index, step in enumerate(evidence["steps"]) if not step["ok"]]
    print(
        json.dumps(
            {
                "scenario": evidence["scenario"],
                "ok": evidence["ok"],
                "steps": len(evidence["steps"]),
                "failed": failed,
            }
        )
    )
    return 0 if evidence["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
