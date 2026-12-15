#!/usr/bin/env python3
"""One safe read through crab-mcp, as a live Agentic UAT receipt.

Spawns the stdio bridge against a running endpoint, initializes an MCP
session, lists tools and calls one read tool. The receipt keeps every expected
and actual value; exit code 0 only when every check passes.

  agent-mcp-uat.py --support "<support>" --evidence .cache/agentic-uat/agent-read.json
"""

import argparse
import json
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

SAFE_READ = "list_tabs"


def send(process, message):
    process.stdin.write(json.dumps(message) + "\n")
    process.stdin.flush()


def request(process, request_id, method, params, timeout=15.0):
    send(
        process,
        {"jsonrpc": "2.0", "id": request_id, "method": method, "params": params},
    )
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        line = process.stdout.readline()
        if not line:
            raise RuntimeError(f"crab-mcp closed stdout while answering {method}")
        message = json.loads(line)
        if message.get("id") == request_id:
            return message
    raise TimeoutError(method)


def bridge_path():
    home = Path.home()
    for candidate in (
        Path.cwd() / "rust/target/debug/crab-mcp",
        home / ".local/bin/crab-mcp",
    ):
        if candidate.exists():
            return candidate
    return Path("crab-mcp")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--support", type=Path, required=True)
    parser.add_argument("--bridge", type=Path, default=bridge_path())
    parser.add_argument("--evidence", type=Path)
    namespace = parser.parse_args()

    evidence = {
        "bridge": str(namespace.bridge),
        "support": str(namespace.support),
        "started_at": datetime.now(timezone.utc).isoformat(),
        "checks": [],
        "ok": True,
    }

    def check(name, expected, actual):
        ok = expected == actual
        evidence["checks"].append(
            {"name": name, "expected": expected, "actual": actual, "ok": ok}
        )
        evidence["ok"] = evidence["ok"] and ok

    discovery = namespace.support / "rust-agent-read.json"
    if discovery.exists():
        evidence["discovery"] = json.loads(discovery.read_text())
        check("discovery is read-only", True, evidence["discovery"].get("read_only"))

    process = subprocess.Popen(
        [str(namespace.bridge), "--support-dir", str(namespace.support)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    try:
        initialized = request(
            process,
            1,
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "clientInfo": {"name": "agentic-uat", "version": "0"},
            },
        )
        evidence["initialize"] = initialized
        check("initialize answered", True, "result" in initialized)
        check(
            "protocol version",
            "2025-11-25",
            initialized.get("result", {}).get("protocolVersion"),
        )
        send(process, {"jsonrpc": "2.0", "method": "notifications/initialized"})

        listing = request(process, 2, "tools/list", {})
        names = [tool.get("name") for tool in listing.get("result", {}).get("tools", [])]
        evidence["tools"] = names
        check("tools listed", True, len(names) > 0)
        check(f"{SAFE_READ} is offered", True, SAFE_READ in names)

        call = request(
            process, 3, "tools/call", {"name": SAFE_READ, "arguments": {}}
        )
        evidence["call"] = call
        result = call.get("result", {})
        check("call answered", True, "result" in call)
        check("call is not an error", False, bool(result.get("isError")))
        text = "".join(
            block.get("text", "")
            for block in result.get("content", [])
            if isinstance(block, dict)
        )
        try:
            payload = json.loads(text)
        except json.JSONDecodeError:
            payload = None
        evidence["read"] = payload
        check("read returned JSON", True, isinstance(payload, dict))
        page = None
        if isinstance(payload, dict):
            check("tool result names its tool", SAFE_READ, payload.get("tool"))
            raw = payload.get("data")
            try:
                page = json.loads(raw) if isinstance(raw, str) else raw
            except json.JSONDecodeError:
                page = None
        evidence["tabs"] = page
        check("data has tabs", True, isinstance(page, dict) and isinstance(page.get("tabs"), list))
        if isinstance(page, dict) and isinstance(page.get("tabs"), list):
            check("count matches tabs", len(page["tabs"]), page.get("count"))
    finally:
        try:
            process.stdin.close()
        except OSError:
            pass
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=5)

    evidence["finished_at"] = datetime.now(timezone.utc).isoformat()
    if namespace.evidence:
        namespace.evidence.parent.mkdir(parents=True, exist_ok=True)
        namespace.evidence.write_text(
            json.dumps(evidence, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
    failed = [item["name"] for item in evidence["checks"] if not item["ok"]]
    print(
        json.dumps(
            {
                "ok": evidence["ok"],
                "checks": len(evidence["checks"]),
                "failed": failed,
            }
        )
    )
    return 0 if evidence["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
