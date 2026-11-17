#!/usr/bin/env python3
"""Exercise the headless download and upload surfaces through the real socket."""
import base64
import http.server
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smoke import Client


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"downloaded-body"
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="hello.txt"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else "rust/target/debug/crab-headless")
    chrome = Path(sys.argv[2] if len(sys.argv) > 2 else
                 "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_port
    html = f'''<input type="file" id="file"><p id="out">wait</p>
<a id="download" href="http://127.0.0.1:{port}/file">download</a>
<script>
const f = document.getElementById('file');
f.addEventListener('change', () => {{
  document.getElementById('out').textContent =
    'file: ' + Array.from(f.files).map(x => x.name).join(',');
}});
</script>'''
    url = "data:text/html," + urllib.parse.quote(html)
    with tempfile.TemporaryDirectory(prefix="crab-transfer-") as support:
        inbox = Path(support) / "agent-uploads"
        inbox.mkdir()
        (inbox / "hello.txt").write_text("upload-body")
        process = subprocess.Popen(
            [str(binary), "--agent", "--support-dir", support,
             "--chrome", str(chrome), "--url", url],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            discovery_path = Path(support) / "rust-agent-headless.json"
            deadline = time.monotonic() + 30
            while not discovery_path.exists():
                assert process.poll() is None, "headless browser exited"
                assert time.monotonic() < deadline, "discovery file never appeared"
                time.sleep(0.1)
            client = Client(json.loads(discovery_path.read_text()), "transfer smoke")
            try:
                tab = "si_headless_1"
                time.sleep(0.4)
                _, upload = client.success("upload_file", {
                    "tab_id": tab, "selector": "#file", "name": "hello.txt"
                })
                assert upload["verified"] is True and upload["files"] == ["hello.txt"], upload
                _, page = client.success("get_page_text", {"tab_id": tab})
                assert "file: hello.txt" in page["text"], page
                for name, code in (("missing.txt", "no_such_file"), ("../escape", "out_of_range")):
                    answer = client.tool("upload_file", {
                        "tab_id": tab, "selector": "#file", "name": name
                    })
                    assert answer.get("isError") and answer["structuredContent"]["code"] == code, answer

                handles = client.success("get_element_handles", {
                    "tab_id": tab, "selector": "#download", "max_handles": 5
                })[1]
                client.success("click", {
                    "tab_id": tab, "handle": handles["elements"][0]["handle"], "diff": "none"
                })
                deadline = time.monotonic() + 10
                while True:
                    _, downloads = client.success("list_downloads", {"limit": 10})
                    if downloads["downloads"] and downloads["downloads"][0]["state"] == "completed":
                        break
                    assert time.monotonic() < deadline, downloads
                    time.sleep(0.2)
                entry = downloads["downloads"][0]
                path = Path(entry["path"])
                assert path.read_bytes() == b"downloaded-body", entry
                print(json.dumps({"result": "pass", "download": entry["filename"],
                                  "upload": upload["files"],
                                  "bytes": len(path.read_bytes())}))
            finally:
                client.close()
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    main()
