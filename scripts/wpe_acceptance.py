"""Independently score ordered WPE accept.sh transcripts from one candidate.

Pass complete, consecutive logs in launch order. Always retain the job history:
a log alone cannot prove that no attempts were omitted or that the host exited 0.
"""
from collections import Counter
import json
from pathlib import Path
import re
import sys

FILES = {"crab-headless", "crab-mcp", "test-wpe.py", "SOURCE.sha256"}
CHECKS = {"broken-keymap-refusal", "journey", "sandboxed-unix-mcp", "fixture-input",
          "interaction-effects", "upload", "wheel", "disconnect-revocation"}
MODES = ("display-free", "headed")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def transcripts(lines):
    """Never carry evidence from one boot into the next."""
    hashes, guest = {}, []
    for line in lines:
        # Build logs may also list a relative SOURCE.sha256 before the first
        # launch. accept.sh hashes the actual files copied to absolute paths.
        match = re.fullmatch(r"([0-9a-f]{64})  (/.+)", line)
        if match and (name := Path(match[2]).name) in FILES:
            require(not guest and name not in hashes, f"unexpected repeated hash: {name}")
            hashes[name] = match[1]
        elif line == "WPE_GUEST_BEGIN":
            require(not guest and hashes.keys() == FILES, "incomplete hashes or nested boot")
            guest.append(line)
        elif line.startswith("TESTBOX_EXIT "):
            require(not guest and line == "TESTBOX_EXIT 0", "unsuccessful or misplaced host exit")
        elif guest:
            guest.append(line)
            if line == "WPE_GUEST_STOP":
                yield hashes, guest
                hashes, guest = {}, []
        elif line.startswith("WPE_"):
            raise ValueError(f"orphan guest record: {line}")
    require(not hashes and not guest, "truncated attempt")


def page(payload, documents):
    trace = json.loads(payload)
    require(isinstance(trace, dict), "invalid page trace")
    doc = trace.get("doc")
    require(isinstance(doc, str) and doc and doc not in documents, "missing or reused document")
    documents.add(doc)
    return trace


def cadence(row, documents):
    client, _, start, end, label, reported, payload = row.split(" ", 6)
    trace = page(payload, documents)
    ticks = trace.get("ticks")
    require(isinstance(ticks, list) and ticks and all(type(t) is int for t in ticks)
            and ticks == sorted(ticks), "invalid edit timestamps")
    start, end = int(start), int(end)
    # Independently reconstruct the first continuous 300 ms of activity.
    first = previous = ticks[0]
    for tick in ticks:
        if tick - previous >= 300:
            first = tick
        previous = tick
        if tick - first >= 300:
            require(tick == trace.get("active") and tick <= start, "late or missing edit marker")
            break
    else:
        raise ValueError("no continuous edit stream")
    window = [start, *(t for t in ticks if start <= t <= end), end]
    gap = max(b-a for a, b in zip(window, window[1:]))
    require(label == "max_gap_ms" and end-start >= 1000 and int(reported) == gap < 300,
            "insufficient edit coverage")
    return client


def verify_network(row, isolation):
    # The network service can run outside the web process sandbox. Validate
    # the observation here; deployment needs separate egress-policy tests.
    prefix = "nonroot no_caps "
    require(row.startswith(prefix), "network process privileges")
    processes = json.loads(row[len(prefix):])
    require(isinstance(processes, list) and processes, "missing network process")
    require(isolation == f"network_loopback_only no_new_privs {len(processes)}",
            "network isolation count or policy")
    for process in processes:
        require(isinstance(process, dict)
                and all(type(process.get(k)) is int for k in ("NoNewPrivs", "Seccomp", "pid_depth"))
                and process["NoNewPrivs"] == 1 and process["Seccomp"] in (0, 1, 2)
                and process["pid_depth"] > 0, "invalid network process observation")


def verify(lines, documents):
    def records(prefix):
        return [line[len(prefix):] for line in lines if line.startswith(prefix)]

    modes = records("WPE_GUEST_MODE ")
    require(len(modes) == 1 and modes[0] in MODES, "guest mode")
    mode = modes[0]
    require(records("RENDERER ") == ["llvmpipe skia_cpu=1 gallivm_perf=nopt"],
            "unexpected guest renderer")
    require(records("WPE_") == ["GUEST_BEGIN", f"GUEST_MODE {mode}", "TEST_START",
                                "REAPED no_children=1 rc=0", "MISSING_RUNTIME_EXIT 127",
                                "GUEST_PASS", "GUEST_STOP"], "guest failure or incomplete teardown")
    reports = [json.loads(line) for line in lines if line.startswith('{"result":')]
    require(len(reports) == 1 and reports[0]["result"] == "pass"
            and isinstance(reports[0].get("checks"), list)
            and all(key in reports[0]["checks"] for key in CHECKS), "missing integration checks")

    phases = ["cold", "presented"] if mode == "headed" else ["cold"]
    n = len(phases)
    # Both transports run on the cold service. The second headed service
    # repeats only the first click with the destination already visible.
    for message, count in [
        ("UNIX original journey and ownership checks passed", 1),
        ("STDIO interaction and wheel passed", 1),
        ("REVOCATION session tabs retired, survivor live", 1),
        ("QUIET property edits reset interval; stopped edits settled", 2),
        ("UPLOAD regular file, exact readback, refusals and replacement", 2),
        ("KEYBOARD trusted editing and selection effects", 2),
    ]:
        require(lines.count(message) == count, f"missing or duplicate: {message}")
    web = records("SANDBOX ")
    require(len(web) == n and all(re.fullmatch(
        r"nonroot no_caps no_new_privs seccomp nested_pid [1-9]\d*", row) for row in web),
        "web sandbox")
    network, isolation = records("NETWORK "), records("ISOLATION ")
    require(len(network) == len(isolation) == n, "network process observation count")
    for row, policy in zip(network, isolation):
        verify_network(row, policy)
    require(records("OBSERVATION ") == ["main errors=1 seen=21 dropped=5 children=1->0 reset=1"],
            "missing or inconsistent document observations")
    transfers = [line for line in lines if re.match(r"^(?:\w+ )?TRANSFER ", line)]
    require(transfers == ["cold TRANSFER 6 cancelled=1 destination=0 bytes=0"],
            "unexpected transfer or missing cancellation")
    quiet, traces = records("QUIET_TRACE "), records("WHEEL_TRACE ")
    require(len(quiet) == len(traces) == 2, "missing transport traces")
    for transport, edits, wheel in zip(("unix:", "stdio:"), quiet, traces):
        client, _, _, payload = wheel.split(" ", 3)
        require(client.startswith(transport) and client == cadence(edits, documents),
                "mismatched transport")
        events = page(payload, documents).get("events")
        require(isinstance(events, list) and len(events) == 1 and isinstance(events[0], list)
                and len(events[0]) >= 6 and events[0][0] is True and events[0][1] is True
                and events[0][2] == "visible" and events[0][5] == 120, "wheel target or focus")
    wheels = records("WHEEL ")
    require(len(wheels) == 2 and all(re.fullmatch(
        r"trusted=1 delta=120 first_y= *120 read_y= *120", row) for row in wheels),
        "wheel delivery or drift")
    results, reads = records("FIRST_RESULT "), records("FIRST_READ ")
    require(len(results) == len(reads) == n, "missing or repeated first click")
    for phase, result, read in zip(phases, results, reads):
        prefix = f"{phase} Pressed "
        require(result.startswith(f"{phase} ok ") and read.startswith(prefix), "click effect")
        trace = page(read[len(prefix):], documents)
        events = trace.get("events", [])
        require(isinstance(events, list) and len(events) == 3 and all(
            isinstance(event, list) and len(event) >= 3 and event[0] == kind
            and event[1] is True and event[2] is True
            for event, kind in zip(events, ("mousedown", "mouseup", "click"))),
            "untrusted, substituted or repeated click")
    if mode == "headed":
        require([row.split(" ")[0] for row in records("FIRST_PIXEL ")] == ["0x69d8", "0xdd5914"]
                and lines.count("PRESENTED synthetic panel") == 2, "headed presentation")
    return mode


def score(logs):
    counts, documents, candidate = Counter(), set(), None
    for log in logs:
        attempts = 0
        for hashes, lines in transcripts(log.splitlines()):
            attempts += 1
            if candidate is None:
                candidate = hashes
            require(hashes == candidate, "changed candidate")
            try:
                mode = verify(lines, documents)
                require(counts.total() != 1 or not counts[mode], "first pair must cover both modes")
                counts[mode] += 1
            except ValueError as error:
                raise ValueError(f"attempt {counts.total()+1}: {error}") from error
        require(attempts, "empty guest log")
    return {"artifacts": candidate, "runs": dict(counts), "distinct_documents": len(documents),
            "passed": all(counts[mode] >= 10 for mode in MODES)}


if __name__ == "__main__":
    try:
        report = score(Path(path).read_text() for path in sys.argv[1:])
    except (ValueError, OSError) as error:
        sys.exit(str(error))
    print(json.dumps(report, sort_keys=True))
    sys.exit(0 if report["passed"] else 1)
