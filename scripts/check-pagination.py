"""Exercise real Blood/WebKit reads over stdio MCP. Only synthetic, loopback data."""

import http.server
import itertools
import json
import runpy
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

mcp = runpy.run_path(str(Path(__file__).with_name("agent-mcp-uat.py")))
TABLE, TEXT = "read_table", "get_page_text"
INTRO = "🦀Aé北京 "


def fixture():
    rows = "".join(
        f"<tr><td>R-{i:04}</td>" + "<td>Normal</td>" * 9 + "</tr>"
        for i in range(500)
    )
    return f"""<!doctype html><meta charset=utf-8><p>{INTRO * 20}</p>
    <input type=checkbox id=other onchange="document.querySelector('p').textContent='🦀Bé北京 '.repeat(20)">
    <input type=checkbox id=rotate onchange="bodyRows.prepend(bodyRows.lastElementChild)">
    <input type=checkbox id=reverse onchange="[...bodyRows.rows].reverse().forEach(r=>bodyRows.append(r))">
    <table id=records><thead><tr><th>ID</th></tr></thead><tbody>{rows}</tbody></table>
    <script>const bodyRows=document.querySelector('tbody')</script>""".encode()


class Page(http.server.BaseHTTPRequestHandler):
    content = fixture()

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(self.content)))
        self.end_headers()
        self.wfile.write(self.content)

    def log_message(self, *_):
        pass


def exercise(process, url):
    sequence = itertools.count(1)

    def rpc(method, **params):
        signal.alarm(20)
        try:
            reply = mcp["request"](process, next(sequence), method, params)
        finally:
            signal.alarm(0)
        assert "error" not in reply, reply
        return reply["result"]

    def call(tool, *, error=None, **args):
        result = rpc("tools/call", name=tool, arguments=args)
        envelope = result["structuredContent"]
        if error:
            assert result.get("isError") and envelope["code"] == error, str(result)[:350]
            assert not envelope["retryable"]
            if error == "stale_revision":
                assert "restart" in envelope["hint"]
            assert not {"text", "rows"} & json.loads(envelope["data"]).keys()
            return
        assert not result.get("isError"), str(result)[:350]
        assert envelope == json.loads(result["content"][0]["text"])
        data = json.loads(envelope["data"])
        if tool in (TEXT, TABLE):
            assert envelope["provenance"] == "pageContent"
            assert 0 < data["mutation_gen"] < 2**53
            if data["truncated"]:
                assert data["next_offset"] > data["offset"]
        return data

    rpc("initialize", protocolVersion="2025-11-25", capabilities={},
        clientInfo={"name": "pagination-check", "version": "1"})
    mcp["send"](process, {"jsonrpc": "2.0", "method": "notifications/initialized"})
    tab = call("open_tab", url=url)["tab_id"]
    table = dict(tab_id=tab, selector="#records")
    assert call("wait_for_rows", **table, min_rows=500, timeout_ms=5000)["met"]

    def cursor(page):
        return dict(offset=page["next_offset"], mutation_gen=page["mutation_gen"])

    def check(name):
        call("check", tab_id=tab, selector="#" + name, checked=True)

    start = time.monotonic()
    first = call(TABLE, **table, limit=200)
    more = cursor(first)
    second = call(TABLE, **table, **more, limit=300)
    assert first["mutation_gen"] == second["mutation_gen"]
    assert [r["cells"][0] for r in first["rows"] + second["rows"]] == [
        f"R-{i:04}" for i in range(500)
    ]
    assert not second["truncated"]
    print(f"500 × 10, two pages: {(time.monotonic() - start) * 1000:.1f} ms")
    start = time.monotonic()
    single = call(TABLE, **table, **more, limit=1)
    assert len(single["rows"]) == 1
    print(f"One-row continuation: {(time.monotonic() - start) * 1000:.1f} ms,"
          f" {len(json.dumps(single).encode())} bytes of decoded data")

    call(TEXT, tab_id=tab, limit=1, error="invalid_limit")
    text = call(TEXT, tab_id=tab, limit=6)
    assert text["text"] == "🦀A" and text["next_offset"] == 5
    call(TEXT, tab_id=tab, offset=1, mutation_gen=text["mutation_gen"], error="invalid_offset")
    part = call(TEXT, tab_id=tab, **cursor(text), limit=8)
    assert (text["text"] + part["text"]) == INTRO.rstrip()
    for tool, page, args in [(TEXT, text, {"tab_id": tab}), (TABLE, first, table)]:
        for extra in [{}, {"mutation_gen": 0}, {"mutation_gen": str(page["mutation_gen"])},
                      {"mutation_gen": page["mutation_gen"] + 1}]:
            call(tool, **args, offset=page["next_offset"], **extra, error="stale_revision")

    check("other")
    assert call(TABLE, **table, **more, limit=1) == single
    call(TEXT, tab_id=tab, **cursor(text), error="stale_revision")
    for action in ("rotate", "reverse"):
        old = call(TEXT, tab_id=tab, limit=20)
        check(action)
        call(TABLE, **table, **more, error="stale_revision")
        call(TEXT, tab_id=tab, **cursor(old), error="stale_revision")
        current = call(TABLE, **table, limit=200)
        assert current["rows"][0]["cells"][0] == ("R-0499" if action == "rotate" else "R-0498")
        more = cursor(current)
    call("close_tab", tab_id=tab)
    print("PASS: exact rows, UTF-8, missing/invalid tokens, outside edit, rotation, reversal and restart")


def timeout(*_):
    raise TimeoutError("MCP reply")


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, timeout)
    with tempfile.TemporaryDirectory() as support, http.server.HTTPServer(("127.0.0.1", 0), Page) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with subprocess.Popen([sys.argv[1], "--support", support, "mcp"],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
                try:
                    exercise(proc, f"http://127.0.0.1:{server.server_port}/")
                finally:
                    proc.stdin.close()
                    try:
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        proc.kill()
        finally:
            server.shutdown()
