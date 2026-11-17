#!/usr/bin/env python3
"""Repeatable task-oriented evaluation for the headless CrabScape MCP surface."""

import argparse
import base64
import functools
import http.server
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time


class EvalFailure(Exception):
    pass


def require(condition, call, expected, actual):
    if not condition:
        raise EvalFailure(
            f"{call}: expected {expected}; actual {json.dumps(actual, ensure_ascii=False, default=str)}"
        )


class Client:
    def __init__(self, discovery, name):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(40)
        self.socket.connect(discovery["socket"])
        self.file = self.socket.makefile("rb")
        self.sequence = 0
        self.call("initialize", {
            "protocolVersion": "2025-11-25",
            "clientInfo": {"name": name},
        })

    def call(self, method, params):
        self.sequence += 1
        request = {
            "jsonrpc": "2.0",
            "id": self.sequence,
            "method": method,
            "params": params,
        }
        self.socket.sendall((json.dumps(request, ensure_ascii=False) + "\n").encode())
        raw = self.file.readline(16 * 1024 * 1024)
        require(raw.endswith(b"\n"), method, "a complete bounded JSON-RPC response", raw[:200])
        response = json.loads(raw)
        require(response.get("id") == request["id"] and "error" not in response,
                method, "a successful JSON-RPC response", response)
        return response["result"]

    def tool(self, name, arguments=None):
        return self.call("tools/call", {"name": name, "arguments": arguments or {}})

    def success(self, name, arguments=None):
        answer = self.tool(name, arguments)
        require(not answer.get("isError"), f"{name}({arguments or {}})", "success", answer)
        envelope = json.loads(answer["content"][0]["text"])
        require(answer.get("structuredContent") == envelope,
                f"{name}({arguments or {}})", "matching structuredContent and text envelope", answer)
        require(envelope.get("tool") == name,
                f"{name}({arguments or {}})", f"envelope tool {name}", envelope)
        return envelope, json.loads(envelope["data"])

    def refused(self, name, arguments, code):
        answer = self.tool(name, arguments)
        actual = answer.get("structuredContent", {})
        require(answer.get("isError") is True and actual.get("code") == code,
                f"{name}({arguments})", f"MCP refusal code {code}", answer)
        return answer

    def close(self):
        try:
            self.file.close()
        finally:
            self.socket.close()


class QuietFixtureHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_args):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--chrome", type=Path, required=True)
    parser.add_argument("--keep", action="store_true", help="keep the temporary support directory")
    args = parser.parse_args()
    require(args.binary.is_file(), "startup", "an existing crab-headless binary", str(args.binary))
    require(args.chrome.is_file(), "startup", "an existing Chrome executable", str(args.chrome))

    fixture_dir = Path(__file__).with_name("fixtures")
    handler = functools.partial(QuietFixtureHandler, directory=str(fixture_dir))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    server_thread = threading.Thread(target=server.serve_forever, daemon=True)
    server_thread.start()
    origin = f"http://127.0.0.1:{server.server_port}"

    support_context = tempfile.TemporaryDirectory(prefix="crab-headless-eval-")
    support = Path(support_context.name)
    process = None
    client = None
    all_clients = []
    thread = None
    slow_result = {}
    try:
        log = (support / "crab-headless.log").open("wb")
        try:
            process = subprocess.Popen(
                [str(args.binary), "--agent", "--support-dir", str(support),
                 "--chrome", str(args.chrome), "--url", "about:blank"],
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        finally:
            log.close()

        discovery_path = support / "rust-agent-headless.json"
        deadline = time.monotonic() + 30
        while not discovery_path.exists():
            require(process.poll() is None, "startup", "service to stay running until discovery", process.returncode)
            require(time.monotonic() < deadline, "startup", "rust-agent-headless.json within 30 seconds", "not found")
            time.sleep(0.1)
        discovery = json.loads(discovery_path.read_text())
        require(discovery.get("scope") == "headless-agent-browser",
                "discovery", "scope=headless-agent-browser", discovery)
        require(Path(discovery["socket"]).exists(), "discovery", "an existing Unix socket", discovery)

        client = Client(discovery, "CrabScape headless eval")
        all_clients.append(client)
        _, caps = client.success("capabilities")
        require(caps.get("tool_count", 0) >= 25,
                "capabilities", "tool_count >= 25 (allowing additional tools)", caps)
        grants = caps.get("capabilities", [])
        require("act:page" in grants and "read:page" in grants,
                "capabilities", "act:page and read:page grants", grants)
        tool_names = {tool.get("name") for tool in caps.get("tools", [])}
        downloads_checked = False
        if "list_downloads" in tool_names:
            _, downloads = client.success("list_downloads")
            require(isinstance(downloads.get("downloads"), list),
                    "list_downloads({})", "downloads to be an array", downloads)
            downloads_checked = True

        first_url = origin + "/index.html"
        _, opened = client.success("open_tab", {"url": "about:blank"})
        tab = opened["tab_id"]
        _, navigated = client.success("navigate", {"tab_id": tab, "url": first_url})
        require(navigated.get("url") == first_url,
                f"navigate(tab_id={tab}, url={first_url})", f"url {first_url}", navigated)
        _, navigation = client.success("wait_for_navigation", {"tab_id": tab, "timeout_ms": 10000})
        require(navigation.get("timed_out") is False and navigation.get("is_loading") is False,
                f"wait_for_navigation(tab_id={tab})", "completed navigation", navigation)
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("CrabScape browser eval" in page.get("text", ""),
                f"get_page_text(tab_id={tab})", "fixture heading and page text", page)

        _, outline = client.success("get_dom_outline", {"tab_id": tab, "max_nodes": 100})
        headings = outline.get("headings", [])
        links = outline.get("links", [])
        require(any(h.get("text") == "CrabScape browser eval" for h in headings),
                f"get_dom_outline(tab_id={tab})", "fixture heading in headings", outline)
        require(any((link.get("href") or "").endswith("/second.html") for link in links),
                f"get_dom_outline(tab_id={tab})", "link to /second.html", outline)

        console_deadline = time.monotonic() + 8
        console = {"entries": []}
        while time.monotonic() < console_deadline:
            _, console = client.success("get_console", {"tab_id": tab})
            entries = console.get("entries", [])
            has_log = any("crab-headless-eval-console" in (entry.get("text") or "") for entry in entries)
            has_dialog = any(entry.get("source") == "dialog" and "eval alert" in (entry.get("text") or "")
                             for entry in entries)
            if has_log and has_dialog:
                break
            time.sleep(0.1)
        require(has_log and has_dialog,
                f"get_console(tab_id={tab})", "console log and auto-dismissed alert dialog entry", console)

        def handle(selector):
            _, result = client.success("get_element_handles", {
                "tab_id": tab, "selector": selector, "max_handles": 5,
            })
            elements = result.get("elements", [])
            require(len(elements) == 1, f"get_element_handles(selector={selector})", "one handle", result)
            return elements[0]

        input_element = handle("#name")
        button_element = handle("#run")
        select_element = handle("#choice")
        heading_element = handle("h1")

        unicode_text = "café 日本🙂"
        _, filled = client.success("fill", {
            "tab_id": tab, "handle": input_element["handle"], "text": unicode_text, "diff": "none",
        })
        require(filled.get("characters") == len(unicode_text),
                f"fill(handle={input_element['handle']}, text={unicode_text!r})",
                f"characters={len(unicode_text)}", filled)
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("value: " + unicode_text in page.get("text", ""),
                f"get_page_text(tab_id={tab}) after fill", f"input value {unicode_text!r}", page)

        client.success("press_key", {"tab_id": tab, "handle": input_element["handle"], "key": "x"})
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("value: " + unicode_text + "x" in page.get("text", ""),
                f"press_key(handle={input_element['handle']}, key=x)", "input value with appended x", page)

        _, clicked = client.success("click", {"tab_id": tab, "handle": button_element["handle"], "diff": "none"})
        require(clicked.get("delivered") is True,
                f"click(handle={button_element['handle']})", "delivered=true", clicked)
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("button clicks: 1" in page.get("text", ""),
                f"click(handle={button_element['handle']})", "button click count 1", page)

        box = button_element["box"]
        _, clicked_at = client.success("click_at", {
            "tab_id": tab,
            "x": box["x"] + box["width"] / 2,
            "y": box["y"] + box["height"] / 2,
            "diff": "none",
        })
        require(clicked_at.get("delivered") is True,
                f"click_at(center of #run)", "delivered=true", clicked_at)
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("button clicks: 2" in page.get("text", ""),
                "click_at(center of #run)", "button click count 2", page)

        _, selected = client.success("select_option", {
            "tab_id": tab, "handle": select_element["handle"], "value": "b", "diff": "none",
        })
        require(selected.get("selection", {}).get("value") == "b",
                f"select_option(handle={select_element['handle']}, value=b)", "selected value b", selected)
        _, page = client.success("get_page_text", {"tab_id": tab})
        require("selected: b" in page.get("text", ""),
                "select_option(value=b)", "change event output selected: b", page)

        _, found = client.success("wait_for_selector", {
            "tab_id": tab, "selector": "#delayed", "timeout_ms": 5000,
        })
        require(found.get("found") is True and found.get("timed_out") is False,
                "wait_for_selector(selector=#delayed)", "found without timeout", found)
        _, quiet = client.success("wait_for_content_quiet", {
            "tab_id": tab, "quiet_ms": 200, "timeout_ms": 5000,
        })
        require(quiet.get("settled") is True and quiet.get("timed_out") is False,
                "wait_for_content_quiet(tab_id=...)", "settled without timeout", quiet)

        # A pending wait on one Unix-socket connection must not serialize another client.
        def long_wait():
            slow = None
            try:
                slow = Client(discovery, "CrabScape eval concurrent wait")
                all_clients.append(slow)
                _, result = slow.success("wait_for_selector", {
                    "tab_id": tab, "selector": "#never-added", "timeout_ms": 2500,
                })
                slow_result["result"] = result
            except Exception as error:  # propagated to the main thread below
                slow_result["error"] = str(error)
            finally:
                if slow is not None:
                    slow.close()
                    if slow in all_clients:
                        all_clients.remove(slow)

        thread = threading.Thread(target=long_wait, daemon=True)
        thread.start()
        time.sleep(0.2)
        started = time.monotonic()
        client.success("get_active_context")
        concurrent_seconds = time.monotonic() - started
        require(concurrent_seconds < 1.0,
                "get_active_context() concurrent with wait_for_selector(#never-added, 2500ms)",
                "second client completes in under 1 second", f"{concurrent_seconds:.3f}s")
        thread.join(timeout=8)
        require(not thread.is_alive(), "wait_for_selector(#never-added, 2500ms)", "wait client completes", "still running")
        require("error" not in slow_result,
                "wait_for_selector(#never-added, 2500ms)", "successful timed-out wait response", slow_result)
        require(slow_result.get("result", {}).get("timed_out") is True,
                "wait_for_selector(#never-added, 2500ms)", "timed_out=true", slow_result)

        far = handle("#far")
        _, in_view = client.success("scroll_into_view", {"tab_id": tab, "handle": far["handle"]})
        require(in_view.get("in_viewport") is True,
                f"scroll_into_view(handle={far['handle']})", "in_viewport=true", in_view)
        before_scroll = (in_view.get("scroll") or {}).get("y", 0)
        _, scrolled = client.success("scroll", {"tab_id": tab, "delta_y": -250})
        require(scrolled.get("delta", {}).get("y") == -250,
                "scroll(delta_y=-250)", "reported delta_y=-250", scrolled)
        require((scrolled.get("scroll") or {}).get("y", 0) < before_scroll,
                "scroll(delta_y=-250)", "vertical page offset decreases", scrolled)

        max_pixel_size = 240
        _, shot = client.success("screenshot", {"tab_id": tab, "max_pixel_size": max_pixel_size})
        require(shot.get("encoding") == "base64" and isinstance(shot.get("data"), str),
                f"screenshot(max_pixel_size={max_pixel_size})", "inline base64 PNG data", shot)
        try:
            png = base64.b64decode(shot["data"], validate=True)
        except Exception as error:
            raise EvalFailure(f"screenshot(max_pixel_size={max_pixel_size}): expected valid base64 PNG; actual {error}")
        require(len(png) >= 33 and png[:8] == b"\x89PNG\r\n\x1a\n" and png[12:16] == b"IHDR",
                "screenshot(data)", "valid PNG signature and IHDR", png[:24].hex())
        png_width = int.from_bytes(png[16:20], "big")
        png_height = int.from_bytes(png[20:24], "big")
        require((png_width, png_height) == (shot.get("width"), shot.get("height")),
                "screenshot(data)", "PNG IHDR dimensions match reported dimensions",
                {"ihdr": [png_width, png_height], "reported": [shot.get("width"), shot.get("height")]})
        require(max(png_width, png_height) <= max_pixel_size,
                f"screenshot(max_pixel_size={max_pixel_size})", f"long edge <= {max_pixel_size}",
                [png_width, png_height])

        client.refused("fill", {"tab_id": tab, "handle": heading_element["handle"], "text": "nope"}, "not_editable")
        client.refused("wait_for_selector", {"tab_id": tab, "selector": "[", "timeout_ms": 1000}, "invalid_selector")

        second_url = origin + "/second.html"
        client.success("navigate", {"tab_id": tab, "url": second_url})
        _, second_navigation = client.success("wait_for_navigation", {"tab_id": tab, "timeout_ms": 10000})
        require(second_navigation.get("timed_out") is False and second_navigation.get("url", "").endswith("/second.html"),
                f"wait_for_navigation(tab_id={tab})", "completed navigation to second page", second_navigation)
        _, second_page = client.success("get_page_text", {"tab_id": tab})
        require("CrabScape second page" in second_page.get("text", ""),
                f"get_page_text(tab_id={tab})", "second page marker", second_page)
        client.refused("fill", {"tab_id": tab, "handle": input_element["handle"], "text": "stale"}, "no_such_handle")
        client.success("close_tab", {"tab_id": tab})
        _, tabs = client.success("list_tabs")
        require(all(row.get("id") != tab for row in tabs.get("tabs", [])),
                f"list_tabs() after close_tab(tab_id={tab})", f"tab {tab} absent", tabs)

        summary = {
            "result": "pass",
            "tool_count": caps["tool_count"],
            "list_downloads_checked": downloads_checked,
            "coverage": [
                "capabilities and grants", "open_tab/navigate/wait_for_navigation/get_page_text",
                "DOM outline and links", "console and auto-dismissed dialog", "Unicode fill and key input",
                "click/click_at/select_option", "scroll_into_view/scroll", "selector and content-quiet waits",
                "nonblocking concurrent wait", "inline bounded PNG screenshot", "typed refusals",
                "second page and close_tab/list_tabs",
            ],
            "screenshot": {"bytes": len(png), "width": png_width, "height": png_height,
                           "max_pixel_size": max_pixel_size},
            "concurrent_request_seconds": round(concurrent_seconds, 3),
        }
        print(json.dumps(summary, ensure_ascii=False))
        return 0
    except EvalFailure as error:
        print(f"FAIL: {error}", file=sys.stderr)
        if process is not None and process.poll() is not None:
            print(f"crab-headless exited with status {process.returncode}; log: {support / 'crab-headless.log'}",
                  file=sys.stderr)
        return 1
    except Exception as error:
        print(f"FAIL: unexpected {type(error).__name__}: {error}", file=sys.stderr)
        print(f"crab-headless log: {support / 'crab-headless.log'}", file=sys.stderr)
        return 1
    finally:
        for connected in list(all_clients):
            try:
                connected.close()
            except OSError:
                pass
        if thread is not None and thread.is_alive():
            thread.join(timeout=1)
        if process is not None:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
        server.shutdown()
        server.server_close()
        server_thread.join(timeout=5)
        if args.keep:
            print(f"kept support directory: {support}", file=sys.stderr)
            support_context._finalizer.detach()
        else:
            support_context.cleanup()


if __name__ == "__main__":
    sys.exit(main())
