#!/usr/bin/env python3
"""Small loopback-only HTTP fixture for Rune/CEF navigation checks."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import argparse
import base64
from email import policy
from email.parser import BytesParser
import hashlib
import json
import time
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parent
NAVIGATION_PAGE = (ROOT / "navigation-fixture.html").read_bytes()
BEFOREUNLOAD_PAGE = (ROOT / "beforeunload-fixture.html").read_bytes()
CAPABILITIES_PAGE = (ROOT / "capabilities-fixture.html").read_text(encoding="utf-8")
LEGACY_PAGE = ROOT / "fixture.html"
MAX_UPLOAD_BYTES = 1024 * 1024
DOWNLOAD_BODY = b"Disposable local download fixture. No real data.\n"
AUTH_BODY = (b'<!doctype html><meta charset="utf-8"><title>Basic auth fixture</title>'
             b'<h1>Basic authentication accepted</h1>'
             b'<script>console.log("RUNE_CEF_AUTH_FIXTURE_ACCEPTED")</script>')
EXPECTED_AUTH = "Basic " + base64.b64encode(b"fixture:fixture").decode("ascii")


class FixtureHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, _format, *_args):
        pass

    def _send(self, status, body, content_type="text/html; charset=utf-8"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path in ("/", "/page/a", "/page/b"):
            self._send(200, NAVIGATION_PAGE)
        elif path == "/capabilities":
            port = self.server.server_address[1]
            page = CAPABILITIES_PAGE.replace("__FIXTURE_PORT__", str(port)).encode("utf-8")
            self._send(200, page)
        elif path == "/frame":
            self._send(200, b'<!doctype html><meta charset="utf-8"><title>Cross-origin fixture frame</title><label for="frame-input">Frame text</label><input id="frame-input" value="Inside localhost frame">')
        elif path == "/download":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Disposition", 'attachment; filename="fixture-download.txt"')
            self.send_header("Content-Length", str(len(DOWNLOAD_BODY)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(DOWNLOAD_BODY)
        elif path == "/auth":
            if self.headers.get("Authorization") != EXPECTED_AUTH:
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="Local fixture", charset="UTF-8"')
                self.send_header("Content-Length", "0")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
            else:
                self._send(200, AUTH_BODY)
        elif path == "/upload":
            self._send(200, b'<!doctype html><meta charset="utf-8"><title>Upload fixture</title><h1>Upload fixture</h1><form action="/upload" method="post" enctype="multipart/form-data"><label for="upload-file">Choose a disposable local file</label><input id="upload-file" name="file" type="file"><button type="submit">Send file</button></form>')
        elif path == "/beforeunload":
            self._send(200, BEFOREUNLOAD_PAGE)
        elif path == "/fixture.html":
            self._send(200, LEGACY_PAGE.read_bytes())
        elif path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/page/b")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif path == "/slow":
            self._send(200, b'<!doctype html><meta charset=utf-8><title>Slow fixture</title><h1>Slow response</h1><p>The page remains loading while this image is pending.</p><img src="/slow-resource" alt="Delayed fixture image">')
        elif path == "/slow-resource":
            try:
                time.sleep(30)
                self._send(200, b'<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="green"/></svg>', "image/svg+xml")
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif path == "/error503":
            self._send(503, b"<!doctype html><meta charset=utf-8><title>503 fixture</title><h1>Service unavailable</h1><p>Fixture error response.</p>")
        else:
            self._send(404, b"<!doctype html><title>Not found</title><h1>Fixture route not found</h1>")

    def do_POST(self):
        if urlsplit(self.path).path != "/upload":
            self._send(404, b"<!doctype html><title>Not found</title><h1>Fixture route not found</h1>")
            return
        try:
            length = int(self.headers.get("Content-Length", "-1"))
        except ValueError:
            length = -1
        if length < 0:
            self._send(411, b"Content-Length required", "text/plain; charset=utf-8")
            return
        if length > MAX_UPLOAD_BYTES:
            self._send(413, b"Upload exceeds 1 MiB limit", "text/plain; charset=utf-8")
            self.close_connection = True
            return
        payload = self.rfile.read(length)
        if len(payload) != length:
            self._send(400, b"Incomplete upload", "text/plain; charset=utf-8")
            return
        content_type = self.headers.get("Content-Type", "")
        message = BytesParser(policy=policy.default).parsebytes(
            b"MIME-Version: 1.0\r\nContent-Type: "
            + content_type.encode("latin-1", errors="replace")
            + b"\r\n\r\n" + payload
        )
        if (message.defects or not message.is_multipart() or message.get_content_subtype() != "form-data"
                or not message.get_boundary()):
            self._send(400, b'{"error":"Malformed multipart upload"}', "application/json; charset=utf-8")
            return

        files = []
        for part in message.iter_parts():
            if part.get_content_disposition() != "form-data" or part.get_filename() is None:
                continue
            content = part.get_payload(decode=True)
            if content is None:
                self._send(400, b'{"error":"Malformed multipart file part"}', "application/json; charset=utf-8")
                return
            files.append({
                "filename": part.get_filename(),
                "byte_count": len(content),
                "sha256": hashlib.sha256(content).hexdigest(),
            })

        if not files:
            self._send(400, b'{"error":"No uploaded files"}', "application/json; charset=utf-8")
            return
        result = json.dumps({"files": files}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        print(f"RUNE_CEF_FIXTURE_UPLOAD {result.decode('utf-8')}", flush=True)
        self._send(200, result, "application/json; charset=utf-8")


class FixtureServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=18796, help="loopback port (default: 18796; use 0 for an ephemeral port)")
    args = parser.parse_args()
    with FixtureServer(("127.0.0.1", args.port), FixtureHandler) as server:
        host, port = server.server_address
        print(f"Rune navigation fixture listening at http://{host}:{port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
