#!/usr/bin/env python3
"""Exercise native page controls through MCP only, in a disposable CEF profile."""
import argparse
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time

PAGE = b"""<!doctype html><meta charset="utf-8"><title>Native controls</title>
<h1 id="ready">Native fixture</h1>
<button id="alert" onclick="alert('Fixture alert');out.textContent='alert returned'">Alert</button>
<button id="confirm" onclick="out.textContent='confirm='+confirm('Continue?')">Confirm</button>
<button id="prompt" onclick="out.textContent='prompt='+prompt('Name?','Default')">Prompt</button>
<button id="dirty" onclick="onbeforeunload=function(e){e.preventDefault();e.returnValue='unsaved'}">Unsaved edits</button>
<button role="combobox" id="custom" onclick="out.textContent='custom clicked'">Custom combobox</button>
<select id="choice"><option value="a">Alpha</option><option value="b">Bravo</option>
<option value="">None</option><option value="x" disabled>Disabled</option>
<optgroup label="disabled group" disabled><option value="g">Grouped</option></optgroup>
<option value="d1">Duplicate</option><option value="d2">Duplicate</option></select>
<select id="alerts" onchange="alert('Selection changed');out.textContent='selection resumed'"><option value="a">A</option><option value="b">B</option></select>
<input id="field-alert" onchange="alert('Field changed');out.textContent='field resumed'">
<input id="file" type="file"><input id="date" type="date"><input id="color" type="color">
<p id="out">ready</p><iframe name="child" src="/child"></iframe>
<script>var out=document.querySelector('#out')</script>"""
CHILD = b'<!doctype html><select id="child-choice"><option value="a">Alpha</option><option value="b">Bravo</option></select>'


class ToolError(RuntimeError):
    pass


class Peer:
    def __init__(self, path, trace):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(8)
        self.socket.connect(path)
        self.file = self.socket.makefile("rwb", buffering=0)
        self.next_id = 0
        self.trace = trace
        self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                     "clientInfo": {"name": "native-controls-smoke", "version": "1"}})

    def request(self, method, params):
        self.next_id += 1
        self.file.write((json.dumps({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params}) + "\n").encode())
        while True:
            line = self.file.readline()
            if not line:
                raise RuntimeError("browser closed the test socket")
            reply = json.loads(line)
            if reply.get("id") != self.next_id:
                continue
            self.trace.write(json.dumps(reply) + "\n")
            self.trace.flush()
            if "error" in reply:
                raise ToolError(str(reply["error"]))
            return reply["result"]

    def call(self, name, **arguments):
        result = self.request("tools/call", {"name": name, "arguments": {k: str(v) for k, v in arguments.items()}})
        text = result["content"][0]["text"]
        if result.get("isError"):
            raise ToolError(text)
        return json.loads(json.loads(text)["data"])

    def refused(self, name, contains, **arguments):
        try:
            self.call(name, **arguments)
        except ToolError as error:
            assert contains in str(error), str(error)
            return
        raise AssertionError(f"{name} unexpectedly succeeded")

    def close(self):
        self.file.close()
        self.socket.close()


def run(peer, base):
    tab = peer.call("open_tab", url=base)["tab_id"]

    def button(selector):
        match = peer.call("wait_for_selector", tab_id=tab, selector=selector, timeout_ms=5000)
        return match["handle"]

    def click(selector):
        peer.call("click", tab_id=tab, handle=button(selector))

    def dialog(kind):
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            state = peer.call("get_dialog", tab_id=tab)
            if state.get("dialog"):
                assert state["dialog"]["kind"] == kind, state
                return state["dialog"]
            time.sleep(.05)
        raise AssertionError(f"{kind} did not appear")

    def text(expected):
        assert expected in peer.call("get_page_text", tab_id=tab, limit=8000)["text"]

    button("#ready")
    assert peer.call("get_dialog", tab_id=tab)["dialog"] is None
    handles = peer.call("get_element_handles", tab_id=tab)["elements"]
    choice = next(e for e in handles if e.get("native_control") == "select")
    peer.refused("click", "select_option", tab_id=tab, handle=choice["handle"])
    peer.refused("press_key", "select_option", tab_id=tab, handle=choice["handle"], key="ArrowDown")
    box = choice["box"]
    peer.refused("click_at", "select_option", tab_id=tab, x=box["x"] + 3, y=box["y"] + 3)
    for kind in ("file", "date", "color"):
        element = next(e for e in handles if e.get("native_control") == kind)
        peer.refused("click", "chooser" if kind == "file" else "set_field", tab_id=tab, handle=element["handle"])
    click("#custom")
    text("custom clicked")
    print("PASS native picker routing and custom combobox input", flush=True)

    selected = peer.call("select_option", tab_id=tab, handle=choice["handle"], label="Bravo")
    assert selected["selection"]["verified"] and selected["selection"]["value"] == "b", selected
    assert selected["verification_scope"] == "element_selection"
    peer.refused("select_option", "ambiguousOption", tab_id=tab, selector="#choice", label="Duplicate")
    for value in ("x", "g"):
        peer.refused("select_option", "disabled", tab_id=tab, selector="#choice", value=value)
    assert peer.call("get_field", tab_id=tab, selector="#choice")["value"] == "b"
    assert peer.call("select_option", tab_id=tab, selector="#choice", value="")["selection"]["verified"]
    print("PASS exact label/value selection, ambiguity and disabled options", flush=True)

    previous = None
    for kind, accept, value, expected in [("alert", True, None, "alert returned"),
        ("confirm", False, None, "confirm=false"), ("confirm", True, None, "confirm=true"),
        ("prompt", True, "café U0001f980", "prompt=café U0001f980"), ("prompt", False, None, "prompt=null")]:
        click("#" + kind)
        pending = dialog(kind)
        peer.refused("get_page_text", pending["id"], tab_id=tab)
        peer.refused("handle_dialog", "no longer pending", tab_id=tab, dialog_id=previous or "dlg_stale", accept="true")
        arguments = {"tab_id": tab, "dialog_id": pending["id"], "accept": str(accept).lower()}
        if value is not None:
            arguments["prompt_text"] = value
        peer.call("handle_dialog", **arguments)
        text(expected)
        previous = pending["id"]
    print("PASS alert, confirm, Unicode prompt, cancel and stale dialog IDs", flush=True)

    started = time.monotonic()
    peer.refused("select_option", "blocked by dialog", tab_id=tab, selector="#alerts", value="b")
    assert time.monotonic() - started < 4, "selection hid its dialog until the renderer timeout"
    pending = dialog("alert")
    peer.call("handle_dialog", tab_id=tab, dialog_id=pending["id"], accept="true")
    text("selection resumed")
    assert peer.call("get_field", tab_id=tab, selector="#alerts")["value"] == "b"
    print("PASS selection-triggered alert releases the interrupted action without retry", flush=True)

    peer.refused("set_field", "blocked by dialog", tab_id=tab, selector="#field-alert", value="new value")
    pending = dialog("alert")
    peer.call("handle_dialog", tab_id=tab, dialog_id=pending["id"], accept="true")
    text("field resumed")
    assert peer.call("get_field", tab_id=tab, selector="#field-alert")["value"] == "new value"
    print("PASS field-triggered alert releases the interrupted action without retry", flush=True)

    frames = peer.call("list_frames", tab_id=tab)["frames"]
    child = next(f for f in frames if f["name"] == "child")
    assert child["is_same_origin_as_top"] is False, child
    assert peer.call("select_option", tab_id=tab, frame_id=child["id"], selector="#child-choice", label="Bravo")["selection"]["verified"]
    assert peer.call("get_field", tab_id=tab, frame_id=child["id"], selector="#child-choice")["value"] == "b"
    print("PASS frame-scoped select", flush=True)

    click("#dirty")
    peer.call("navigate", tab_id=tab, url=base + "next")
    pending = dialog("before_unload")
    peer.call("handle_dialog", tab_id=tab, dialog_id=pending["id"], accept="false")
    text("Native fixture")
    peer.call("navigate", tab_id=tab, url=base + "next")
    pending = dialog("before_unload")
    peer.call("handle_dialog", tab_id=tab, dialog_id=pending["id"], accept="true")
    peer.call("wait_for_load_state", tab_id=tab, state="settled", timeout_ms=5000)
    assert peer.call("get_dialog", tab_id=tab)["dialog"] is None
    peer.refused("handle_dialog", "no longer pending", tab_id=tab, dialog_id=pending["id"], accept="true")
    text("Native fixture")
    print("PASS before-unload stay/leave, navigation reset and subsequent responsiveness", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("dist/CrabScape-Native.app"))
    args = parser.parse_args()
    root = Path(tempfile.mkdtemp(prefix="crab-native-controls-", dir="/private/tmp"))

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(CHILD if self.path == "/child" else PAGE.replace(b'src="/child"', f'src="http://localhost:{server.server_port}/child"'.encode()))
        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    process = None
    peer = None
    print(f"Evidence directory: {root}", flush=True)
    try:
        environment = dict(os.environ, CRAB_SUPPORT_DIR=str(root), CRAB_CDP="off", CRAB_AGENT_HTTP="off")
        with (root / "app.log").open("wb") as log, (root / "replies.jsonl").open("w") as trace:
            process = subprocess.Popen([str(args.app.resolve() / "Contents/MacOS/CrabApp")], env=environment, stdout=log, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + 20
            while not (root / "agent-surface.json").exists():
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("fixture app did not publish discovery")
                time.sleep(.1)
            discovery = json.loads((root / "agent-surface.json").read_text())
            peer = Peer(discovery["mcpSocketPath"], trace)
            run(peer, f"http://127.0.0.1:{server.server_port}/")
    finally:
        if peer:
            peer.close()
        if process and process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
                print("Fixture cleanup required force termination; this is not a graceful-quit check.", flush=True)
        server.shutdown()


if __name__ == "__main__":
    main()
