#!/usr/bin/env python3
"""Exercise the current app's real CEF input via its local MCP socket.

Launch a disposable browser with CRAB_SUPPORT_DIR, then pass the same directory:
    python3 spike/tools/coop-engine-probe.py --support-dir /private/tmp/crab-probe/support

Only tabs created by this connection are addressed. No external website or credential is used.
The probe checks rendered effects; a successful tool acknowledgement alone never passes a case.
"""

import argparse
import json
from pathlib import Path
import re
import socket
import sys
import time
from urllib.parse import quote


class ToolError(RuntimeError):
    pass


class Browser:
    def __init__(self, support, client_name="coop-engine-probe", read_only=False):
        discovery = json.loads((Path(support) / "agent-surface.json").read_text())
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.settimeout(20)
        self.socket.connect(discovery["readOnlySocketPath" if read_only else "mcpSocketPath"])
        self.stream = self.socket.makefile("rwb", buffering=0)
        self.sequence = 0
        self.notifications = []
        self.rpc("initialize", {
            "protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": client_name, "version": "1"},
        })
        self.stream.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')

    def rpc(self, method, params=None):
        self.sequence += 1
        request = {"jsonrpc": "2.0", "id": self.sequence, "method": method}
        if params is not None:
            request["params"] = params
        self.stream.write((json.dumps(request) + "\n").encode())
        while True:
            line = self.stream.readline()
            if not line:
                raise ToolError("browser disconnected")
            response = json.loads(line)
            if response.get("id") != self.sequence:
                if response.get("method") == "notifications/crab/person_turn":
                    self.notifications.append(response)
                continue
            if "error" in response:
                raise ToolError(json.dumps(response["error"]))
            return response.get("result", {})

    def call(self, name, **arguments):
        result = self.rpc("tools/call", {"name": name, "arguments": arguments})
        text = "\n".join(block.get("text", "") for block in result.get("content", []))
        if result.get("isError"):
            raise ToolError(text)
        envelope = json.loads(text)
        payload = envelope.get("data", {})
        return json.loads(payload) if isinstance(payload, str) else payload

    def handle(self, tab, selector):
        result = self.call("wait_for_selector", tab_id=tab, selector=selector, timeout_ms=5000)
        if not result.get("found") or not result.get("handle"):
            raise AssertionError(f"selector did not become addressable: {selector}: {result}")
        return result["handle"]

    def text(self, tab):
        return self.call("get_page_text", tab_id=tab, limit=32768)["text"]

    def close(self):
        self.stream.close()
        self.socket.close()


FIXTURE = """<!doctype html><meta charset="utf-8"><title>Cooperation engine fixture</title>
<style>body{margin:20px;font:16px sans-serif}input,button{display:block;margin:14px 0}
#coveredWrap{position:relative;width:180px;height:60px}#overlay{position:absolute;inset:0;background:#ddd}
</style><h1>Cooperation engine fixture</h1>
<input id="field" aria-label="Draft" value="original" oninput="document.querySelector('#value').textContent='Value: '+this.value" onkeydown="if(event.key==='Enter')document.querySelector('#keyResult').textContent='Enter witnessed'">
<p id="value">Value: original</p>
<p id="keyResult">No Enter</p>
<input id="readonly" readonly value="read-only"><input id="disabled" disabled value="disabled">
<button id="button" onclick="document.querySelector('#clicked').textContent='Click witnessed'">Run action</button>
<p id="clicked">No click</p>
<div id="coveredWrap"><button id="covered" onclick="document.querySelector('#coveredResult').textContent='WRONG TARGET CLICKED'">Covered action</button><div id="overlay"></div></div>
<p id="coveredResult">Covered target unchanged</p><p id="scrollResult">Scroll: 0</p>
<div style="height:2200px"></div><p>Bottom</p>
<script>addEventListener('scroll',()=>document.querySelector('#scrollResult').textContent='Scroll: '+Math.round(scrollY));</script>
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--support-dir", required=True)
    args = parser.parse_args()
    browser = Browser(args.support_dir)
    results = []
    tabs = []

    def expect(condition, message):
        if not condition:
            raise AssertionError(message)

    def rejected(name, **arguments):
        try:
            browser.call(name, **arguments)
        except ToolError as error:
            return str(error)
        raise AssertionError(f"{name} incorrectly accepted unsafe input")

    def observe(tab, predicate, message):
        deadline = time.monotonic() + 3
        while True:
            text = browser.text(tab)
            if predicate(text):
                return text
            if time.monotonic() >= deadline:
                raise AssertionError(message + ": " + repr(text))
            time.sleep(0.025)

    def case(name, body):
        try:
            detail = body()
            results.append({"case": name, "passed": True, "detail": detail})
            print("PASS", name, flush=True)
        except Exception as error:
            results.append({"case": name, "passed": False, "detail": str(error)})
            print("FAIL", name, str(error), flush=True)

    try:
        fixture_url = "data:text/html;charset=utf-8," + quote(FIXTURE)
        tab = browser.call("open_tab", url=fixture_url)["tab_id"]
        tabs.append(tab)
        field = browser.handle(tab, "#field")

        def unicode_fill():
            value = "Crab 🦀 café e\u0301 中文"
            browser.call("fill", tab_id=tab, handle=field, text=value)
            return observe(tab, lambda text: "Value: " + value in text, "Unicode did not reach the field")
        case("Unicode field replacement reaches the real renderer", unicode_fill)

        def replacing_existing_value():
            browser.call("fill", tab_id=tab, handle=field, text="replacement")
            text = observe(tab, lambda text: "Value: replacement" in text, "replacement did not reach the field")
            expect("originalreplacement" not in text, "fill appended instead of replacing")
            return text
        case("fill replaces existing text", replacing_existing_value)

        def repeated_unicode_fill():
            for index in range(12):
                value = f"Iteration {index}: 🦀 e\u0301 👨‍👩‍👧‍👦"
                browser.call("fill", tab_id=tab, handle=field, text=value)
            return observe(tab, lambda text: "Value: " + value in text, "repeated Unicode insertion failed")
        case("repeated Unicode insertion preserves the renderer and parameter lifetime", repeated_unicode_fill)

        def clear_field():
            browser.call("fill", tab_id=tab, handle=field, text="")
            return observe(tab, lambda text: any(line.strip() == "Value:" for line in text.splitlines()), "empty fill failed to clear")
        case("empty fill clears the field", clear_field)

        case("read-only field refuses text", lambda: rejected(
            "fill", tab_id=tab, handle=browser.handle(tab, "#readonly"), text="must not write"))
        case("disabled field refuses text", lambda: rejected(
            "fill", tab_id=tab, handle=browser.handle(tab, "#disabled"), text="must not write"))
        case("covered element refuses click", lambda: rejected(
            "click", tab_id=tab, handle=browser.handle(tab, "#covered")))

        def trusted_click():
            browser.call("click", tab_id=tab, handle=browser.handle(tab, "#button"))
            return observe(tab, lambda text: "Click witnessed" in text, "click did not reach button")
        case("native click reaches an unobscured button", trusted_click)

        def control_key():
            browser.call("press_key", tab_id=tab, handle=field, key="Enter")
            return observe(tab, lambda text: "Enter witnessed" in text, "Enter did not reach the targeted field")
        case("native control key reaches the targeted renderer", control_key)

        def scroll_page():
            before = re.search(r"Scroll: (-?\d+)", browser.text(tab)).group(1)
            browser.call("scroll", tab_id=tab, delta_y=600)
            return observe(tab, lambda text: re.search(r"Scroll: (-?\d+)", text).group(1) != before, "wheel did not move the page")
        case("scroll changes the real viewport", scroll_page)

        case("javascript navigation is refused", lambda: rejected(
            "navigate", tab_id=tab, url="javascript:document.body.innerText='BYPASS';void(0)"))

        def stale_handle():
            browser.call("navigate", tab_id=tab, url="data:text/html;charset=utf-8," + quote(FIXTURE.replace("original", "new document")))
            observe(tab, lambda text: "Value: new document" in text, "the new document did not load")
            current = browser.handle(tab, "#field")
            expect(current != field, "new document reused old handle")
            detail = rejected("fill", tab_id=tab, handle=field, text="must not write")
            expect("must not write" not in browser.text(tab), "stale handle wrote to the replacement document")
            return detail
        case("navigation invalidates old element handles", stale_handle)
    finally:
        for tab in tabs:
            try:
                browser.call("close_tab", tab_id=tab)
            except Exception:
                pass
        browser.close()

    print(json.dumps(results, indent=2, ensure_ascii=False))
    return 0 if results and all(result["passed"] for result in results) else 1


if __name__ == "__main__":
    sys.exit(main())
