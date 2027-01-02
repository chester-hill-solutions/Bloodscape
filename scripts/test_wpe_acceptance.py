"""Synthetic transcript tests only. These do not run WebKit."""
import json
import unittest

from wpe_acceptance import score


def boot(number, headed=False):
    mode = "headed" if headed else "display-free"
    lines = [f"{i:064x}  /tmp/run/{name}" for i, name in enumerate(
        ("crab-headless", "crab-mcp", "test-wpe.py", "SOURCE.sha256"))]
    lines += ["WPE_GUEST_BEGIN", "RENDERER llvmpipe skia_cpu=1 gallivm_perf=nopt",
              f"WPE_GUEST_MODE {mode}", "WPE_TEST_START"]

    def click(phase, colour):
        lines.extend(["SANDBOX nonroot no_caps no_new_privs seccomp nested_pid 2",
                      'NETWORK nonroot no_caps [{"NoNewPrivs":1,"Seccomp":0,"pid_depth":1}]',
                      "ISOLATION network_loopback_only no_new_privs 1"])
        if headed:
            lines.append(f"FIRST_PIXEL {colour} 420")
        events = [[name, True, True, True] for name in ("mousedown", "mouseup", "click")]
        trace = json.dumps({"doc": f"{mode}-{number}-{phase}", "events": events})
        lines.extend([f"FIRST_RESULT {phase} ok 421 500 wall_ms 123",
                      f"FIRST_READ {phase} Pressed {trace}"])

    click("cold", "0x69d8")
    lines.append("UNIX original journey and ownership checks passed")
    for client in ("unix:abc", "stdio:def"):
        doc = f"{mode}-{number}-{client}"
        quiet = json.dumps({"doc": doc, "active": 400, "ticks": list(range(100, 1501, 100))})
        lines.append(f"QUIET_TRACE {client} tab4 500 1500 max_gap_ms 100 {quiet}")
        wheel = json.dumps({"doc": doc+"-wheel", "events": [[True, True, "visible", 640, 400, 120]]})
        lines.append(f"WHEEL_TRACE {client} tab12 1600 {wheel}")
    interactions = (["PRESENTED synthetic panel"] if headed else []) + [
        "QUIET property edits reset interval; stopped edits settled",
        "KEYBOARD trusted editing and selection effects",
        "UPLOAD regular file, exact readback, refusals and replacement"]
    lines += interactions + ["OBSERVATION main errors=1 seen=21 dropped=5 children=1->0 reset=1",
                             "REVOCATION session tabs retired, survivor live"]
    lines += ["WHEEL trusted=1 delta=120 first_y= 120 read_y= 120"] * 2
    lines += interactions + ["STDIO interaction and wheel passed"]
    lines.append("cold TRANSFER 6 cancelled=1 destination=0 bytes=0")
    if headed:
        click("presented", "0xdd5914")
    lines += [json.dumps({"result": "pass", "checks": [
        "broken-keymap-refusal", "journey", "sandboxed-unix-mcp", "fixture-input",
        "interaction-effects", "upload", "wheel", "disconnect-revocation"]}),
        "WPE_REAPED no_children=1 rc=0", "WPE_MISSING_RUNTIME_EXIT 127",
        "WPE_GUEST_PASS", "WPE_GUEST_STOP"]
    return "\n".join(lines) + "\n"


class AcceptanceTests(unittest.TestCase):
    def test_ten_per_mode(self):
        logs = [boot(i) + boot(i, True) for i in range(10)]
        logs[0] = "f"*64 + "  SOURCE.sha256\n" + logs[0]
        self.assertFalse(score(logs[:-1] + [boot(9)])["passed"])
        self.assertFalse(score([boot(0, True)] + [boot(i) for i in range(20)])["passed"])
        with self.assertRaisesRegex(ValueError, "first pair"):
            score([boot(0), boot(1), boot(2, True)])
        result = score(logs)
        self.assertTrue(result["passed"])
        self.assertEqual(result["distinct_documents"], 110)

    def test_never_pool_attempts(self):
        first = boot(0)
        with self.assertRaisesRegex(ValueError, "orphan guest record"):
            score(["WPE_REAPED no_children=1 rc=1\n" + first])
        with self.assertRaisesRegex(ValueError, "empty guest log"):
            score([first, ""])
        with self.assertRaisesRegex(ValueError, "reused document"):
            score([first, first])
        with self.assertRaisesRegex(ValueError, "changed candidate"):
            score([first, boot(1).replace("0"*64, "f"*64)])
        with self.assertRaisesRegex(ValueError, "attempt 2"):
            score([first + boot(1).replace("rc=0", "rc=1") + boot(2)])

    def test_incomplete_or_ambiguous(self):
        log = boot(1, True)
        for old, new in [
            ("SOURCE.sha256", "wrong"), ("WPE_GUEST_STOP", ""),
            ("WPE_GUEST_PASS", "WPE_GUEST_LEAK"), ("EXIT 127", "EXIT 0"),
            ("no_children=1", "no_children=0"), ("nested_pid 2", "nested_pid 0"),
            ("seccomp", "absent"), ("cold ok", "cold outcome_unknown"),
            ("gallivm_perf=nopt", "gallivm_perf=default"),
            ("RENDERER ", "MISSING "), ("RENDERER ", "RENDERER other\nRENDERER "),
            ("WPE_TEST_START", "WPE_TEST_START\nTESTBOX_EXIT 1"),
            ("ISOLATION ", "ABSENT "), ("no_new_privs 1", "no_new_privs 2"),
            ("network_loopback_only", "unrestricted"), ("dropped=5", "dropped=0"),
            ("reset=1", "reset=0"), ("children=1->0", "children=1->1"),
            ("cold TRANSFER", "presented TRANSFER"), ("TRANSFER 6", "TRANSFER 5"),
            ("cancelled=1", "cancelled=0"), ("destination=0", "destination=1"),
            ("bytes=0", "bytes=1"), ("bytes=0", "bytes=0\ncold TRANSFER 7"),
            ('"mousedown", true', '"mousedown", false'), ('"click"', '"mousedown"'),
            ("Pressed", "ready"), ("first_y= 120", "first_y= 3200"),
            ("read_y= 120", "read_y= 119"), ("QUIET", "SKIPPED"),
            ("STDIO interaction and wheel passed", "STDIO failed"),
            ("WHEEL_TRACE stdio:def", "WHEEL_TRACE unix:abc"),
            ("max_gap_ms 100", "max_gap_ms 101"), ('"active": 400', '"active": 700'),
            ("600, 700, 800", "600, 600, 600"), ('true, true, "visible"', 'true, false, "visible"'),
            ("WPE_GUEST_STOP", "WPE_GUEST_STOP\nTESTBOX_EXIT 1"),
            ("0xdd5914", "0x69d8"), ('"journey"', '"other"'),
            ("WPE_GUEST_PASS", "WPE_GUEST_PASS\nWPE_GUEST_PASS"),
        ]:
            with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                score([log.replace(old, new, 1)])

    def test_network_observations_are_per_process(self):
        log = boot(1)
        row = next(line for line in log.splitlines() if line.startswith("NETWORK "))
        prefix = "NETWORK nonroot no_caps "
        process = {"NoNewPrivs": 1, "Seccomp": 2, "pid_depth": 2}
        two = log.replace("no_new_privs 1", "no_new_privs 2")
        score([two.replace(row, prefix + json.dumps([process, process]))])
        for invalid in [[], process, True, [None], [process, {}],
                        [process, process | {"pid_depth": 0}],
                        [process, process | {"NoNewPrivs": 0}],
                        [process | {"NoNewPrivs": True}], [process | {"Seccomp": 3}]]:
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "network"):
                base = two if isinstance(invalid, list) and len(invalid) == 2 else log
                score([base.replace(row, prefix + json.dumps(invalid))])
        with self.assertRaisesRegex(ValueError, "network"):
            score([log.replace(row, row + "\nNETWORK root")])
