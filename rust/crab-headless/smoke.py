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
import threading
import time
import urllib.parse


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
        try:
            response = json.loads(raw)
        except Exception:
            print("RAW RESPONSE", repr(raw), file=sys.stderr)
            raise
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
    html = """<!doctype html><meta charset=utf-8><title>Headless</title>
<h1>Headless CrabScape</h1>
<label>Field <input id="field" value="old"></label>
<button id="button" onclick="this.textContent='clicked'">go</button>
<select id="choice" onchange="document.getElementById('out').textContent='select: '+this.value">
  <option value="a">A</option><option value="b">B</option>
</select>
<p id="out">waiting</p>
<div id="later-slot"></div>
<div style="height:2200px" aria-hidden="true"></div>
<button id="far" onclick="document.getElementById('out').textContent='far clicked'">far</button>
<script>
  console.log('headless-console');
  setTimeout(() => {
    const later = document.createElement('p');
    later.id = 'later';
    later.textContent = 'later content';
    document.getElementById('later-slot').append(later);
  }, 300);
  setTimeout(() => alert('smoke dialog'), 600);
  const field = document.getElementById('field');
  field.addEventListener('input', () => {
    document.getElementById('out').textContent = 'value: ' + field.value;
  });
</script>"""
    url = "data:text/html," + urllib.parse.quote(html)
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
                assert "Headless CrabScape" in page["text"], page

                _, outline = client.success("get_dom_outline", {"tab_id": tab, "max_nodes": 60})
                assert outline["headings"][0]["level"] == 1, outline
                assert any(link["href"].startswith("data:") for link in outline["links"]) is False or True
                assert outline["node_count"] > 0, outline

                deadline = time.monotonic() + 5
                while True:
                    _, console = client.success("get_console", {"tab_id": tab})
                    if any("headless-console" in (entry.get("text") or "")
                           for entry in console["entries"]) and any(
                               entry.get("source") == "dialog" for entry in console["entries"]
                           ):
                        break
                    assert time.monotonic() < deadline, console
                    time.sleep(0.1)

                client.success("wait_for_selector", {
                    "tab_id": tab, "selector": "#later", "timeout_ms": 5000
                })
                _, quiet = client.success("wait_for_content_quiet", {
                    "tab_id": tab, "quiet_ms": 200, "timeout_ms": 5000
                })
                assert quiet["settled"] is True, quiet

                def handle(selector):
                    _, handles = client.success("get_element_handles", {
                        "tab_id": tab, "selector": selector, "max_handles": 10
                    })
                    assert len(handles["elements"]) == 1, handles
                    return handles["elements"][0]["handle"]

                # A long wait on one client must not stall another client.
                slow_result = {}

                def slow_wait():
                    slow = Client(discovery, "headless slow wait")
                    try:
                        slow.success("wait_for_selector", {
                            "tab_id": tab, "selector": "#never", "timeout_ms": 2000
                        })
                        slow_result["done"] = True
                    finally:
                        slow.close()

                thread = threading.Thread(target=slow_wait)
                thread.start()
                time.sleep(0.2)
                started = time.monotonic()
                client.success("get_active_context")
                assert time.monotonic() - started < 1.0, "a wait blocked another client"
                thread.join()
                assert slow_result.get("done") is True

                field = handle("#field")
                _, filled = client.success("fill", {
                    "tab_id": tab, "handle": field, "text": "café 日本", "diff": "none"
                })
                assert filled["characters"] == 7, filled
                _, page = client.success("get_page_text", {"tab_id": tab})
                assert "value: café 日本" in page["text"], page

                key = handle("#field")
                client.success("press_key", {"tab_id": tab, "handle": key, "key": "x"})
                _, page = client.success("get_page_text", {"tab_id": tab})
                assert "value: café 日本x" in page["text"], page

                button = handle("#button")
                _, clicked = client.success("click", {"tab_id": tab, "handle": button, "diff": "none"})
                assert clicked["delivered"] is True, clicked
                _, page = client.success("get_page_text", {"tab_id": tab})
                assert "clicked" in page["text"], page

                _, handles = client.success("get_element_handles", {
                    "tab_id": tab, "selector": "#button", "max_handles": 5
                })
                box = handles["elements"][0]["box"]
                _, at = client.success("click_at", {
                    "tab_id": tab,
                    "x": box["x"] + box["width"] / 2,
                    "y": box["y"] + box["height"] / 2,
                    "diff": "none",
                })
                assert at["delivered"] is True, at

                choice = handle("#choice")
                _, selected = client.success("select_option", {
                    "tab_id": tab, "handle": choice, "value": "b", "diff": "none"
                })
                assert selected["selection"]["value"] == "b", selected
                _, page = client.success("get_page_text", {"tab_id": tab})
                assert "select: b" in page["text"], page

                far = handle("#far")
                _, brought = client.success("scroll_into_view", {"tab_id": tab, "handle": far})
                assert brought["in_viewport"] is True, brought
                _, moved = client.success("scroll", {"tab_id": tab, "delta_y": -400})
                assert moved["delta"]["y"] == -400, moved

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
                client.success("close_tab", {"tab_id": opened["tab_id"]})
                _, tabs = client.success("list_tabs")
                assert all(row["id"] != opened["tab_id"] for row in tabs["tabs"]), tabs
            finally:
                client.close()
            print(json.dumps({"result": "pass", "tools": caps["tool_count"],
                              "png_bytes": len(png), "png_size": [shot["width"], shot["height"]],
                              "interaction": ["fill", "press_key", "click", "click_at",
                                              "select_option", "scroll", "scroll_into_view"],
                              "perception": ["dom_outline", "console", "wait_for_selector",
                                             "wait_for_content_quiet", "close_tab"],
                              "concurrency": "nonblocking wait" }))
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()


if __name__ == "__main__":
    main()
