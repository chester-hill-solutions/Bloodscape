#!/usr/bin/env python3
"""Record the external attachment contract against a real endpoint.

Starts `crab-headless --agent`, waits for discovery, checks `crab-mcp`, drives
one stdio MCP session through `crab-mcp` (navigate, read, screenshot, download,
close tab), sends SIGTERM, then asserts that the socket, discovery file and
browser processes are gone. Prints one JSON receipt.

    python3 rust/crab-headless/integration_receipt.py \
        --headless rust/target/debug/crab-headless \
        --mcp rust/target/debug/crab-mcp \
        --headed
"""
import argparse
import base64
import http.server
import json
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path

MACOS_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


class StdioMcp:
    """The MCP session exactly as a host sees it: crab-mcp's stdin/stdout."""

    def __init__(self, binary, support):
        self.process = subprocess.Popen(
            [str(binary), "--support-dir", str(support)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self.sequence = 0

    def call(self, method, params, timeout=30):
        self.sequence += 1
        request = {"jsonrpc": "2.0", "id": self.sequence, "method": method,
                   "params": params}
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        ready, _, _ = select.select([self.process.stdout], [], [], timeout)
        assert ready, f"{method}: no response within {timeout}s"
        raw = self.process.stdout.readline()
        assert raw.endswith("\n"), f"{method}: incomplete line {raw!r}"
        response = json.loads(raw)
        assert response.get("id") == request["id"], response
        assert "error" not in response, response
        return response["result"]

    def success(self, name, arguments=None):
        answer = self.call("tools/call", {"name": name, "arguments": arguments or {}})
        assert not answer.get("isError"), answer
        envelope = json.loads(answer["content"][0]["text"])
        return envelope, json.loads(envelope["data"])

    def close(self):
        if self.process.poll() is None:
            self.process.stdin.close()
            self.process.wait(timeout=10)


def rss_kib(needle):
    total = 0
    for line in subprocess.check_output(
        ["ps", "-axo", "rss=,command="], text=True
    ).splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and needle in parts[1]:
            total += int(parts[0])
    return total


def processes_matching(needle):
    matches = []
    for line in subprocess.check_output(
        ["ps", "-axo", "pid=,ppid=,command="], text=True
    ).splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and needle in parts[2]:
            matches.append({"pid": int(parts[0]), "ppid": int(parts[1]),
                            "command": parts[2]})
    return matches


def wait_for_no_processes(needle, timeout=5):
    """Chromium helpers can outlive the browser process by a moment."""
    deadline = time.monotonic() + timeout
    remaining = processes_matching(needle)
    while remaining and time.monotonic() < deadline:
        time.sleep(0.1)
        remaining = processes_matching(needle)
    return remaining


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--headless", type=Path, default=Path("rust/target/debug/crab-headless"))
    parser.add_argument("--mcp", type=Path, default=Path("rust/target/debug/crab-mcp"))
    parser.add_argument("--chrome", type=Path, default=Path(MACOS_CHROME))
    parser.add_argument("--headed", action="store_true")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    # A local origin for the download leg; data: downloads are not reliable.
    payload = b"receipt-download-body"

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="receipt.txt"')
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, *_):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    download_url = f"http://127.0.0.1:{server.server_port}/file"

    html = f"""<!doctype html><meta charset=utf-8><title>Receipt</title>
<h1>receipt</h1><a id="download" href="{download_url}">download</a>
<pre id="identity"></pre>
<script>
  const r = Intl.DateTimeFormat().resolvedOptions();
  document.getElementById('identity').textContent =
    navigator.userAgent + '|' + r.timeZone + '|' + r.locale;
</script>"""
    page_url = "data:text/html," + urllib.parse.quote(html)

    receipt = {"mode": "headed" if args.headed else "headless"}
    with tempfile.TemporaryDirectory(prefix="crab-receipt-") as support_dir:
        support = Path(support_dir)
        command = [
            str(args.headless), "--agent", "--support-dir", str(support),
            "--chrome", str(args.chrome), "--url", "about:blank",
            "--timezone", "America/Toronto", "--locale", "en-CA",
        ]
        if args.headed:
            command.append("--headed")
        started = time.monotonic()
        process = subprocess.Popen(
            command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True
        )
        discovery_path = support / "rust-agent-headless.json"
        try:
            deadline = started + 20
            discovery = None
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    raise AssertionError(
                        f"browser exited {process.returncode}: {process.stderr.read()}"
                    )
                try:
                    discovery = json.loads(discovery_path.read_text())
                    break
                except (OSError, ValueError):
                    time.sleep(0.02)
            assert discovery, "discovery did not appear within 20 s"
            receipt["startup_ms"] = round((time.monotonic() - started) * 1000)
            receipt["discovery"] = {
                "scope": discovery.get("scope"),
                "protocol_version": discovery.get("protocol_version"),
                "socket": discovery.get("socket"),
            }
            socket_path = Path(discovery["socket"])
            receipt["socket_mode"] = oct(socket_path.stat().st_mode & 0o777)
            receipt["run_dir_mode"] = oct(socket_path.parent.stat().st_mode & 0o777)

            version = subprocess.run(
                [str(args.mcp), "--version"], capture_output=True, text=True, check=True
            )
            receipt["crab_mcp_version"] = version.stdout.strip()

            check_started = time.monotonic()
            check = subprocess.run(
                [str(args.mcp), "--check", "--support-dir", str(support)],
                capture_output=True, text=True,
            )
            receipt["check"] = {
                "exit": check.returncode,
                "ms": round((time.monotonic() - check_started) * 1000),
                "stderr": check.stderr.strip().splitlines()[-1] if check.stderr else "",
            }
            assert check.returncode == 0, check

            client = StdioMcp(args.mcp, support)
            client.call("initialize", {"protocolVersion": "2025-11-25",
                                       "clientInfo": {"name": "aboiteau-receipt",
                                                      "version": "1"}})
            tools = client.call("tools/list", {})
            receipt["advertised_tool_count"] = len(tools.get("tools", []))
            _, caps = client.success("capabilities")
            receipt["executable_tool_count"] = caps["tool_count"]
            _, context = client.success("get_active_context")
            tab = context["tab"]["id"]
            _, navigated = client.success("navigate", {"tab_id": tab, "url": page_url})
            assert navigated.get("tab_id") == tab or navigated.get("url"), navigated
            deadline = time.monotonic() + 10
            while True:
                _, page = client.success("get_page_text", {"tab_id": tab, "limit": 4096})
                if "receipt" in page.get("text", ""):
                    break
                assert time.monotonic() < deadline, page
                time.sleep(0.1)
            receipt["identity"] = page["text"].strip().splitlines()[-1]
            receipt["rss_kib"] = rss_kib(str(support))

            _, shot = client.success("screenshot", {"tab_id": tab, "max_pixel_size": 400})
            png = base64.b64decode(shot["data"])
            assert png[:8] == b"\x89PNG\r\n\x1a\n", png[:8]
            receipt["screenshot"] = {
                "bytes": len(png),
                "width": shot["width"],
                "height": shot["height"],
                "inline_base64": True,
            }

            _, handles = client.success("get_element_handles", {
                "tab_id": tab, "selector": "#download", "max_handles": 1,
            })
            handle = handles["elements"][0]["handle"]
            client.success("click", {"tab_id": tab, "handle": handle, "diff": "none"})
            deadline = time.monotonic() + 10
            while True:
                _, downloads = client.success("list_downloads", {"limit": 10})
                done = [d for d in downloads["downloads"] if d.get("state") == "completed"]
                if done:
                    break
                assert time.monotonic() < deadline, downloads
                time.sleep(0.1)
            entry = done[0]
            downloaded = Path(entry.get("path") or entry.get("file") or "")
            receipt["download"] = {
                "directory": str(support / "downloads"),
                "name": entry.get("filename") or entry.get("name"),
                "path": str(downloaded),
                "bytes": downloaded.stat().st_size if downloaded.is_file() else None,
            }

            _, closed = client.success("close_tab", {"tab_id": tab})
            receipt["close_tab"] = closed
            client.close()
        finally:
            server.shutdown()
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
            receipt["exit_code"] = process.returncode

            deadline = time.monotonic() + 5
            while (discovery_path.exists() or
                   (socket_path.exists() if "socket_path" in locals() else False)) and \
                    time.monotonic() < deadline:
                time.sleep(0.05)
            receipt["teardown"] = {
                "discovery_removed": not discovery_path.exists(),
                "socket_removed": not (socket_path.exists() if "socket_path" in locals() else True),
                "browser_processes": wait_for_no_processes(str(support)),
            }
            assert receipt["teardown"]["discovery_removed"], receipt
            assert receipt["teardown"]["socket_removed"], receipt
            assert not receipt["teardown"]["browser_processes"], receipt

    print(json.dumps(receipt, indent=2, sort_keys=True))
    if args.out:
        args.out.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
