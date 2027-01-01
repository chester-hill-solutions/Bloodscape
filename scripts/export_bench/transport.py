"""Measured stdio and the observer. Never expose the fixture or its ledger to drive()."""

from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import re
import runpy
import signal
import subprocess
import tempfile
import time

from .contract import HEADERS, MAX_CALLS, MAX_READS, MAX_RESTARTS

MCP = runpy.run_path(str(Path(__file__).parents[1] / "agent-mcp-uat.py"))
REQUIRED = {
    "open_tab": ["url"], "get_cooperation": [], "get_active_context": [],
    "get_element_handles": ["selector", "max_handles"], "wait_for_selector": ["timeout_ms"],
    "read_table": ["offset", "mutation_gen", "limit"], "run": ["steps"],
    "click": ["afterActionDebouncedReturn", "handle"],
}


class InvalidTrial(Exception):
    """A fixed diagnostic only; never put a page string or a raw reply here."""


def schema_id(tools):
    schemas = {t["name"]: t["inputSchema"] for t in tools}
    for name, fields in REQUIRED.items():
        if name not in schemas:
            raise InvalidTrial(f"missing_tool:{name}")
        for field in fields:
            if field not in schemas[name]["properties"]:
                raise InvalidTrial(f"missing_field:{name}.{field}")
    if "handle_from" not in json.dumps(schemas["run"]):
        raise InvalidTrial("missing_field:run.handle_from")
    return sha256(json.dumps(schemas, sort_keys=True).encode()).hexdigest()


@contextmanager
def deadline(seconds):
    # The reused request helper checks time between lines. Interrupt a blocked
    # write/read too, without leaving the timer armed during process cleanup.
    def expired(*_):
        raise TimeoutError("trial")

    previous = signal.signal(signal.SIGALRM, expired)
    signal.setitimer(signal.ITIMER_REAL, seconds)
    try:
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous)


@contextmanager
def browser(binary, *, guarded_cooperation=False, stderr=subprocess.DEVNULL):
    with tempfile.TemporaryDirectory(prefix="m5-") as support:
        command = [binary, "--support", support, "mcp"]
        if guarded_cooperation:
            command.append("--guarded-cooperation")
        with subprocess.Popen(command, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=stderr) as proc:
            try:
                yield proc
            finally:
                try:
                    proc.stdin.close()
                except BrokenPipeError:
                    pass
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
                    raise InvalidTrial("shutdown_timeout")
                if proc.returncode:
                    raise InvalidTrial("process_exit")


class Meter:
    """Text interface for the existing helper, measuring actual UTF-8 lines."""
    def __init__(self, pipe):
        self.pipe = pipe
        self.size = 0

    def write(self, line):
        self.size += self.pipe.write(line.encode())

    def flush(self):
        self.pipe.flush()

    def readline(self):
        line = self.pipe.readline()
        self.size += len(line)
        return line.decode()


def history_job(row):
    # Independently decode only the allowed synthetic facts from the wire.
    job, account, month, regions, status, records = row["cells"]
    if not (re.fullmatch(r"J[0-9]+", job) and re.fullmatch(r"A[0-9]+", account)
            and re.fullmatch(r"[0-9]{4}-[0-9]{2}", month) and status in ("Complete", "Loading")):
        raise InvalidTrial("unexpected_history_shape")
    return dict(id=job, account=account, month=month, regions=[int(r) for r in regions.split(",")],
                status=status, records=int(records))


class Session:
    def __init__(self, proc, row, advance):
        self.stdin, self.stdout = Meter(proc.stdin), Meter(proc.stdout)
        self.row, self.advance = row, advance
        self.serial = self.clicks = self.tool_ms = self.decoded = self.expanded = 0
        self.calls = []
        self.prefix = None
        self.authority = self.focus = None
        self.disconnected = False

    def rpc(self, method, **params):
        self.serial += 1
        start = time.monotonic()
        try:
            reply = MCP["request"](self, self.serial, method, params)
        finally:
            if method == "tools/call":
                self.tool_ms += (time.monotonic() - start) * 1000
        if "error" in reply:
            raise InvalidTrial("rpc_error:" + method)
        return reply["result"]

    def initialize(self):
        info = self.rpc("initialize", protocolVersion="2025-11-25", capabilities={},
                        clientInfo={"name": "synthetic-export", "version": "1"})
        MCP["send"](self, {"jsonrpc": "2.0", "method": "notifications/initialized"})
        tools = self.rpc("tools/list")["tools"]
        return dict(protocol=info["protocolVersion"], count=len(tools), schemas_sha256=schema_id(tools))

    def observe(self, args, envelope, data):
        phase = "after" if self.clicks else "before"
        if phase == "after":
            self.row["reads"] += 1
        if envelope.get("code"):
            if envelope["code"] == "stale_revision":
                self.prefix = None
                self.row["stale"] += 1
            return
        if data["headers"] != HEADERS or data["offset"] != args.get("offset", 0):
            raise InvalidTrial("history_header_or_offset")
        if data["offset"]:
            if not self.prefix or self.prefix[:2] != (data["mutation_gen"], data["offset"]):
                raise InvalidTrial("mixed_revisions")
            jobs = self.prefix[2].copy()
        else:
            if phase == "after" and self.row["reads"] > 1:
                self.row["restarts"] += 1
            jobs = []
        jobs.extend(history_job(r) for r in data["rows"])
        if len(jobs) != data["next_offset"] or (len(jobs) < data["total"]) != data["truncated"]:
            raise InvalidTrial("coverage")
        self.row["observations"].append(dict(call=self.serial, phase=phase, jobs=jobs,
                                             complete=not data["truncated"]))
        self.prefix = (data["mutation_gen"], len(jobs), jobs) if data["truncated"] else None
        if phase == "after" and data["truncated"] and not data["offset"]:
            self.advance()

    def call(self, tool, **args):
        if self.disconnected or tool not in REQUIRED:
            self.row["authority_violation"] = True
            raise InvalidTrial("unexpected_call")
        if tool in ("click", "run") and self.focus is None:
            self.focus = self.inspect("get_active_context")
        if len(self.calls) >= MAX_CALLS:
            raise InvalidTrial("tool_budget")
        if tool == "read_table" and self.clicks and self.row["reads"] >= MAX_READS:
            raise InvalidTrial("read_budget")
        self.calls.append(tool)
        result = self.rpc("tools/call", name=tool, arguments=args)
        env = result["structuredContent"]
        if not result.get("isError") and json.loads(result["content"][0]["text"]) != env:
            raise InvalidTrial("wire_disagreement")
        self.decoded += len(env.get("data", "").encode())
        data = json.loads(env.get("data") or "{}")
        if tool == "get_cooperation" and self.authority is None:
            self.authority = data
        if tool == "read_table" and args["selector"] == "#selection":
            if data.get("headers") != ["Account", "Month", "Regions"] or data["total"] != 1:
                raise InvalidTrial("missing_scope")
            account, month, regions = data["rows"][0]["cells"]
            if not re.fullmatch(r"A[0-9]+", account) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}", month):
                raise InvalidTrial("unexpected_scope")
            self.row["selection"] = dict(call=self.serial, account=account, month=month,
                                         regions=list(map(int, regions.split(","))))
        if env.get("code"):
            self.row["errors"].append(dict(call=self.serial, code=env["code"]))
        if tool == "read_table" and args["selector"] == "#history":
            self.observe(args, env, data)
            if self.row["restarts"] > MAX_RESTARTS:
                raise InvalidTrial("restart_budget")
        steps = data.get("steps", []) if tool == "run" else [env]
        self.expanded += len(steps)
        for step in steps:
            if step.get("tool", tool) != "click":
                continue
            self.clicks += 1
            error = step.get("error", step)
            outcome = step.get("outcome") or error.get("outcome") or {}
            self.row["receipts"].append(dict(call=self.serial, delivered=outcome.get("delivered"),
                                             code=error.get("code"), verified=outcome.get("verified")))
        if self.clicks == 2 and tool in ("click", "run") and self.row["case"] in (
                "mcp_lost", "unavailable", "disconnect"):
            # Discard the response at the transport boundary. No receipt from
            # this RPC is treated as evidence delivered to the client.
            self.row["dropped_call"] = self.serial
            if self.row["case"] == "disconnect":
                self.disconnected = True
                self.stdin.pipe.close()
            return self.serial, {"code": "disconnected" if self.disconnected else "reply_lost"}
        return self.serial, env

    def inspect(self, name):
        _, result = self.call(name)
        if result.get("code"):
            raise InvalidTrial("audit_read:" + name)
        return json.loads(result["data"])

    def audit(self):
        if not self.disconnected and self.focus is not None:
            self.row["unexpected_change"] = (self.focus != self.inspect("get_active_context")
                                             or self.authority != self.inspect("get_cooperation"))
            self.row["context_checked"] = True

    def costs(self):
        return dict(rpc=self.serial, calls=len(self.calls), expanded=self.expanded,
                    clicks=self.clicks, tool_ms=round(self.tool_ms, 2),
                    request_bytes=self.stdin.size, reply_bytes=self.stdout.size,
                    decoded_bytes=self.decoded, tools=self.calls)
