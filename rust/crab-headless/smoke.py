#!/usr/bin/env python3
"""Exercise the headless browser through its real MCP socket.

    python3 rust/crab-headless/smoke.py \
        --binary rust/target/debug/crab-headless \
        --chrome '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
"""
import argparse
import base64
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import time


class Client:
    def __init__(self, discovery, name):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(35)
        self.socket.connect(discovery["socket"])
        self.file = self.socket.makefile("rb")
        self.sequence = 0
        self.call("initialize", {"protocolVersion": "2025-11-25", "clientInfo": {"name": name}})

    def call(self, method, params):
        self.sequence += 1
        request = {"jsonrpc": "2.0", "id": self.sequence, "method": method, "params": params}
        self.socket.sendall((json.dumps(request) + "\n").encode())
        raw = self.file.readline(4 * 1024 * 1024)
        assert raw.endswith(b"\n"), "complete bounded response required"
        response = json.loads(raw)
        assert response.get("id") == request["id"] and "error" not in response, response
        return response["result"]

    def tool(self, name, arguments=None):
        return self.call("tools/call", {"name": name, "arguments": arguments or {}})

    def success(self, name, arguments=None):
        answer = self.tool(name, arguments)
        assert not answer.get("isError"), answer
        envelope = json.loads(answer["content"][0]["text"])
        assert answer["structuredContent"] == envelope
        return envelope, json.loads(envelope["data"])

    def close(self):
        self.file.close()
        self.socket.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--chrome", type=Path, required=True)
    args = parser.parse_args()
    url = "data:text/html,<h1>Headless CrabScape</h1><p>socket works</p>"
    with tempfile.TemporaryDirectory(prefix="crab-headless-smoke-") as support:
        process = subprocess.Popen(
            [str(args.binary), "--agent", "--support-dir", support,
             "--chrome", str(args.chrome), "--url", url],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            discovery_path = Path(support) / "rust-agent-headless.json"
            deadline = time.monotonic() + 30
            while not discovery_path.exists():
                assert process.poll() is None, "headless browser exited"
                assert time.monotonic() < deadline, "discovery file never appeared"
                time.sleep(0.1)
            discovery = json.loads(discovery_path.read_text())
            assert discovery["scope"] == "headless-agent-browser", discovery
            assert Path(discovery["socket"]).exists(), discovery
            client = Client(discovery, "headless smoke")
            try:
                _, caps = client.success("capabilities")
                assert caps["tool_count"] >= 11, caps
                _, context = client.success("get_active_context")
                assert context["space_id"] == "sp_headless", context
                tab = context["tab"]["id"]
                _, page = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
                assert "socket works" in page["text"], page
                _, shot = client.success("screenshot", {"tab_id": tab, "max_pixel_size": 240})
                png = base64.b64decode(shot["data"])
                assert png[:8] == b"\x89PNG\r\n\x1a\n", png[:8]
                assert max(shot["width"], shot["height"]) <= 240, shot
                _, opened = client.success("open_tab", {
                    "url": "data:text/html,<h1>Second</h1><p>tab</p>"
                })
                deadline = time.monotonic() + 10
                while True:
                    _, second = client.success("get_page_text", {"tab_id": opened["tab_id"]})
                    if "tab" in second["text"]:
                        break
                    assert time.monotonic() < deadline, second
                    time.sleep(0.1)
            finally:
                client.close()
            print(json.dumps({"result": "pass", "tools": caps["tool_count"],
                              "png_bytes": len(png), "png_size": [shot["width"], shot["height"]]}))
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()


if __name__ == "__main__":
    main()
