#!/usr/bin/env python3
"""Verify the loopback TCP bridge speaks the same MCP protocol."""
import json, pathlib, socket, subprocess, sys, tempfile, time

binary = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "rust/target/debug/crab-headless")
chrome = sys.argv[2] if len(sys.argv) > 2 else "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
with tempfile.TemporaryDirectory(prefix="crab-tcp-") as support:
    process = subprocess.Popen([str(binary), "--agent", "--support-dir", support,
                                "--chrome", chrome, "--tcp", "127.0.0.1:0"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        tcp_path = pathlib.Path(support) / "tcp.json"
        deadline = time.monotonic() + 30
        while not tcp_path.exists():
            assert process.poll() is None, "headless browser exited"
            assert time.monotonic() < deadline, "tcp.json never appeared"
            time.sleep(0.1)
        address = json.loads(tcp_path.read_text())["address"]
        host, port = address.rsplit(":", 1)
        with socket.create_connection((host, int(port)), timeout=10) as sock:
            stream = sock.makefile("rb")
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
            print(json.dumps({"result": "pass", "address": address, "tools": data["tool_count"]}))
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
