#!/usr/bin/env python3
"""Exercise frame discovery and frame-scoped reads through the real socket."""
import http.server
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smoke import Client


class Handler(http.server.BaseHTTPRequestHandler):
    cross_port = 0

    def do_GET(self):
        port = self.server.server_port
        if self.path == "/nested":
            body = b"""<h1>Nested frame</h1>
<input id='inner-field' value='old'>
<button id='inner-button' onclick="document.getElementById('inner-out').textContent='clicked'">inner button</button>
<p id='inner-out'>wait</p>"""
        elif self.path == "/frame":
            body = b"""<h1>Inner frame</h1>
<iframe id='nested' src='/nested'></iframe>
<input id='inner-field' value='old'>
<button id='inner-button' onclick="document.getElementById('inner-out').textContent='clicked'">inner button</button>
<p id='inner-out'>wait</p>"""
        else:
            body = (
                f"<h1>Top</h1><iframe id='same' src='/frame'></iframe>"
                f"<iframe id='cross' src='http://127.0.0.1:{self.cross_port}/frame'></iframe>"
            ).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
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
    cross = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=cross.serve_forever, daemon=True).start()
    Handler.cross_port = cross.server_port
    url = f"http://127.0.0.1:{server.server_port}/"
    with tempfile.TemporaryDirectory(prefix="crab-frames-") as support:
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
            client = Client(json.loads(discovery_path.read_text()), "frame smoke")
            try:
                tab = "si_headless_1"
                deadline = time.monotonic() + 10
                while True:
                    _, frames = client.success("list_frames", {"tab_id": tab})
                    if len(frames["frames"]) >= 3:
                        break
                    assert time.monotonic() < deadline, frames
                    time.sleep(0.2)
                children = [f for f in frames["frames"] if not f["is_main"]]
                assert len(children) >= 3, frames
                relations = {f["relation"] for f in children}
                assert {"same-origin", "cross-origin"} <= relations, frames
                for frame in children:
                    _, handles = client.success("get_element_handles", {
                        "tab_id": tab, "frame_id": frame["frame_id"],
                        "selector": "#inner-field", "max_handles": 5
                    })
                    assert len(handles["elements"]) == 1, handles
                    assert handles["elements"][0]["id"] == "inner-field", handles
                    assert handles["coordinates"] == "frame", handles
                    _, outline = client.success("get_dom_outline", {
                        "tab_id": tab, "frame_id": frame["frame_id"], "max_nodes": 20
                    })
                    assert outline["headings"][0]["text"] in {"Inner frame", "Nested frame"}, outline

                    field = client.success("get_element_handles", {
                        "tab_id": tab, "frame_id": frame["frame_id"],
                        "selector": "#inner-field", "max_handles": 5
                    })[1]["elements"][0]["handle"]
                    client.success("fill", {
                        "tab_id": tab, "handle": field, "text": "frame text", "diff": "none"
                    })
                    _, refreshed = client.success("get_element_handles", {
                        "tab_id": tab, "frame_id": frame["frame_id"],
                        "selector": "#inner-field", "max_handles": 5
                    })
                    assert refreshed["elements"][0]["text"] == "frame text", refreshed

                    button = client.success("get_element_handles", {
                        "tab_id": tab, "frame_id": frame["frame_id"],
                        "selector": "#inner-button", "max_handles": 5
                    })[1]["elements"][0]["handle"]
                    client.success("click", {
                        "tab_id": tab, "handle": button, "diff": "none"
                    })
                    deadline = time.monotonic() + 5
                    while True:
                        _, out = client.success("get_element_handles", {
                            "tab_id": tab, "frame_id": frame["frame_id"],
                            "selector": "#inner-out", "max_handles": 5
                        })
                        if out["elements"][0]["text"] == "clicked":
                            break
                        assert time.monotonic() < deadline, out
                        time.sleep(0.1)
                answer = client.tool("get_element_handles", {
                    "tab_id": tab, "frame_id": "fr_missing", "selector": "#inner-field"
                })
                assert answer.get("isError") and answer["structuredContent"]["code"] == "no_such_frame", answer
                print(json.dumps({"result": "pass", "frames": len(frames["frames"]),
                                  "relations": sorted(relations)}))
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
            cross.shutdown()
            cross.server_close()


if __name__ == "__main__":
    main()
