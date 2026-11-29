#!/usr/bin/env python3
"""Verify the TCP bridge speaks the same MCP protocol."""
import argparse
import json
import pathlib
import socket
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", nargs="?", default="rust/target/debug/crab-headless")
parser.add_argument(
    "chrome",
    nargs="?",
    default="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
)
parser.add_argument("--token-file", type=pathlib.Path)
args = parser.parse_args()

binary = pathlib.Path(args.binary)
chrome = args.chrome
token = args.token_file.read_bytes() if args.token_file else None
if token and token.endswith(b"\n"):
    token = token[:-1]

with tempfile.TemporaryDirectory(prefix="crab-tcp-") as support:
    command = [
        str(binary),
        "--agent",
        "--support-dir",
        support,
        "--chrome",
        chrome,
        "--tcp",
        "127.0.0.1:0",
    ]
    if args.token_file:
        command.extend(["--tcp-token-file", str(args.token_file)])
    process = subprocess.Popen(
        command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    try:
        tcp_path = pathlib.Path(support) / "tcp.json"
        deadline = time.monotonic() + 30
        while not tcp_path.exists():
            assert process.poll() is None, "headless browser exited"
            assert time.monotonic() < deadline, "tcp.json never appeared"
            time.sleep(0.1)
        discovery = json.loads(tcp_path.read_text())
        address = discovery["address"]
        assert discovery["auth"] == ("token" if token is not None else "loopback-only")
        host, port = address.rsplit(":", 1)
        with socket.create_connection((host, int(port)), timeout=10) as sock:
            stream = sock.makefile("rb")
            if token is not None:
                sock.sendall(b"AUTH " + token + b"\n")
                auth = json.loads(stream.readline())
                assert auth == {"auth": "ok"}, auth
            sock.sendall((json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                                      "params": {"protocolVersion": "2025-11-25",
                                                 "clientInfo": {"name": "tcp-smoke"}}}) + "\n").encode())
            init = json.loads(stream.readline())
            assert "result" in init, init
            sock.sendall((json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                      "params": {"name": "capabilities", "arguments": {}}}) + "\n").encode())
            caps = json.loads(stream.readline())["result"]
            envelope = json.loads(caps["content"][0]["text"])
            data = json.loads(envelope["data"])
            assert data["tool_count"] >= 28, data
            print(
                json.dumps(
                    {
                        "result": "pass",
                        "address": address,
                        "auth": discovery["auth"],
                        "tools": data["tool_count"],
                    }
                )
            )
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
