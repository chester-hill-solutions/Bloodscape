import http.client
import base64
import hashlib
import html
import json
import os
import re
import shutil
import socket
import ssl
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

import fixture_server
from fixture_tls import ensure_fixture_tls
from fixture_server import (
    AUTH_CONTROL_HEADER, AUTH_SESSION_COOKIE, DOWNLOAD_BODY,
    DOWNLOAD_INTERRUPTED_ADVERTISED_BYTES, DOWNLOAD_INTERRUPTED_PREFIX_BYTES,
    DOWNLOAD_LARGE_BYTES, DOWNLOAD_LIFECYCLE_BYTES, DOWNLOAD_LIFECYCLE_CHUNK_BYTES,
    DOWNLOAD_PATTERN, DOWNLOAD_UNKNOWN_BYTES, FIXTURE_ACCOUNT, FIXTURE_CLIENT,
    FIXTURE_PASSWORD, FIXTURE_SCOPE, FixtureHandler, FixtureServer, MAX_UPLOAD_BYTES,
    PDF_FIXTURE_BODY, TLS_CACHE_DIR, TLS_CERT_PATH, TLS_KEY_PATH, enable_fixture_tls,
)
CONTROL_TOKEN = "fixture-control-token"


class FixtureServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = FixtureServer(("127.0.0.1", 0), FixtureHandler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.port = cls.server.server_address[1]
        cls.base = f"http://127.0.0.1:{cls.port}"
        cls.tls_server = enable_fixture_tls(FixtureServer(("127.0.0.1", 0), FixtureHandler))
        cls.tls_server.auth_state = cls.server.auth_state
        cls.tls_thread = threading.Thread(target=cls.tls_server.serve_forever, daemon=True)
        cls.tls_thread.start()
        cls.tls_port = cls.tls_server.server_address[1]
        cls.tls_base = f"https://127.0.0.1:{cls.tls_port}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=2)
        cls.tls_server.shutdown()
        cls.tls_server.server_close()
        cls.tls_thread.join(timeout=2)

    def setUp(self):
        self.server.auth_state.reset()

    def request(self, method, path, body=None, headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        connection.request(method, path, body=body, headers=headers or {})
        response = connection.getresponse()
        payload = response.read()
        result = (response.status, dict(response.getheaders()), payload)
        connection.close()
        return result

    def login(self, username=FIXTURE_ACCOUNT, password=FIXTURE_PASSWORD):
        return self.request("POST", "/auth-session/login",
                            urlencode({"username": username, "password": password}),
                            {"Content-Type": "application/x-www-form-urlencoded"})

    def logout(self, cookie):
        return self.request("POST", "/auth-session/logout", b"",
                            {"Content-Type": "application/x-www-form-urlencoded",
                             "Cookie": cookie})

    def expire(self, cookie):
        return self.request("POST", "/auth-session/expire", b"",
                            {"Content-Type": "application/x-www-form-urlencoded",
                             "Cookie": cookie})

    def oauth_start(self, cookie, client=FIXTURE_CLIENT, host=None):
        headers = {} if cookie is None else {"Cookie": cookie}
        if host is not None:
            headers["Host"] = host
        return self.request("GET", f"/auth-session/oauth/start?client={client}",
                            headers=headers)

    def oauth_approve(self, cookie, path):
        return self.request("GET", path, headers={"Cookie": cookie})

    def control_state(self, token=CONTROL_TOKEN):
        status, _, body = self.request("GET", "/control/auth-session/state",
                                       headers={AUTH_CONTROL_HEADER: token})
        self.assertEqual(status, 200)
        return json.loads(body)

    def control_reset(self, token=CONTROL_TOKEN):
        return self.request("POST", "/control/auth-session/reset", b"",
                            {AUTH_CONTROL_HEADER: token})

    @staticmethod
    def cookie_pair(set_cookie):
        return set_cookie.split(";", 1)[0].strip()

    @staticmethod
    def approve_path(consent_page):
        match = re.search(r'href="(/auth-session/oauth/approve\?[^"]+)"', consent_page)
        assert match, "Fixture consent page has no approve link"
        return html.unescape(match.group(1))

    def golden_sequence(self):
        """Drive the deterministic login/oauth/logout/login/expire fixture path."""
        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        first_cookie = self.cookie_pair(headers["Set-Cookie"])
        self.assertIn("fixture-session-1", first_cookie)

        status, _, consent = self.oauth_start(first_cookie)
        self.assertEqual(status, 200)
        status, _, _ = self.oauth_approve(first_cookie, self.approve_path(consent.decode("utf-8")))
        self.assertEqual(status, 303)

        status, headers, _ = self.logout(first_cookie)
        self.assertEqual(status, 303)
        self.assertIn("Max-Age=0", headers["Set-Cookie"])

        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        second_cookie = self.cookie_pair(headers["Set-Cookie"])
        self.assertIn("fixture-session-2", second_cookie)

        status, _, _ = self.expire(second_cookie)
        self.assertEqual(status, 303)
        return self.control_state()

    def test_capabilities_page_uses_distinct_loopback_origin_and_labels_actions(self):
        with urlopen(self.base + "/capabilities", timeout=2) as response:
            page = response.read().decode("utf-8")
        self.assertIn(f"http://localhost:{self.port}/frame", page)
        self.assertIn('for="upload-file"', page)
        self.assertIn('for="upload-files"', page)
        self.assertIn('multiple accept="text/plain"', page)
        self.assertIn('id="read-upload-files"', page)
        self.assertIn('RUNE_CEF_FILE_SELECTION ', page)
        self.assertIn("Array.from(input.files || [], file => ({name: file.name, size: file.size}))", page)
        self.assertIn("input.addEventListener(eventType", page)
        self.assertIn("Schedule authentication request", page)
        self.assertIn("setTimeout(() => { window.location.href = '/auth'; }, 1500)", page)
        self.assertIn('href="/download"', page)
        self.assertIn('href="/websocket"', page)
        self.assertIn('href="/web-platform"', page)
        self.assertIn("window.open('/page/b'", page)

    def test_canvas_and_worker_fixture_routes_are_same_origin_and_accessible(self):
        status, headers, page = self.request("GET", "/web-platform")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertIn(b"role=\"img\"", page)
        self.assertIn(b"blue square is on the left", page)
        self.assertIn(b"<label for=\"worker-number\">", page)
        self.assertIn(b"role=\"status\"", page)

        status, headers, script = self.request("GET", "/worker-fixture.js")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "application/javascript; charset=utf-8")
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertIn(b"Number.isSafeInteger", script)

    def test_optional_self_signed_tls_fixture_serves_only_controlled_loopback_page(self):
        connection = http.client.HTTPSConnection(
            "127.0.0.1", self.tls_port, timeout=3,
            context=ssl._create_unverified_context(),
        )
        connection.connect()
        certificate = connection.sock.getpeercert(binary_form=True)
        connection.request("GET", "/tls")
        response = connection.getresponse()
        body = response.read()
        connection.close()

        expected_certificate = ssl.PEM_cert_to_DER_cert(TLS_CERT_PATH.read_text(encoding="ascii"))
        self.assertEqual(response.status, 200)
        self.assertIn(b"Self-signed TLS fixture", body)
        self.assertEqual(certificate, expected_certificate)
        self.assertTrue(TLS_KEY_PATH.is_file())
        self.assertEqual(stat.S_IMODE(TLS_CACHE_DIR.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(TLS_KEY_PATH.stat().st_mode), 0o600)

    def test_fixture_tls_is_generated_on_demand_and_reused_in_private_cache(self):
        with tempfile.TemporaryDirectory() as temporary:
            cache = Path(temporary) / ".cache" / "fixture-tls"
            cert_path, key_path = ensure_fixture_tls(cache)
            cert_bytes = cert_path.read_bytes()
            key_bytes = key_path.read_bytes()
            self.assertTrue(cert_path.is_file())
            self.assertTrue(key_path.is_file())
            self.assertEqual(stat.S_IMODE(cache.stat().st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(key_path.stat().st_mode), 0o600)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(certfile=cert_path, keyfile=key_path)

            reused_cert, reused_key = ensure_fixture_tls(cache)
            self.assertEqual(reused_cert, cert_path)
            self.assertEqual(reused_key, key_path)
            self.assertEqual(reused_cert.read_bytes(), cert_bytes)
            self.assertEqual(reused_key.read_bytes(), key_bytes)

    def test_loopback_websocket_echo_requires_same_loopback_origin(self):
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        expected_accept = base64.b64encode(
            hashlib.sha1((key + fixture_server.WEBSOCKET_GUID).encode("ascii")).digest()
        ).decode("ascii")
        connection = socket.create_connection(("127.0.0.1", self.port), timeout=3)
        reader = connection.makefile("rb")
        connection.sendall((
            "GET /websocket HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{self.port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            "Sec-WebSocket-Version: 13\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Origin: http://127.0.0.1:{self.port}\r\n\r\n"
        ).encode("ascii"))
        status = reader.readline().decode("ascii").strip()
        headers = {}
        while True:
            line = reader.readline()
            if line in (b"\r\n", b"\n", b""):
                break
            name, value = line.decode("ascii").split(":", 1)
            headers[name.lower()] = value.strip()
        self.assertIn("101", status)
        self.assertEqual(headers.get("sec-websocket-accept"), expected_accept)

        payload = b"fixture-loopback-echo"
        mask = os.urandom(4)
        masked = bytes(value ^ mask[index % 4] for index, value in enumerate(payload))
        connection.sendall(bytes((0x81, 0x80 | len(payload))) + mask + masked)
        first, second = reader.read(2)
        self.assertEqual(first & 0x0F, 1)
        self.assertEqual(second & 0x80, 0, "Server frames must not be masked")
        response = reader.read(second & 0x7F)
        self.assertEqual(response, payload)

        close_mask = os.urandom(4)
        close_payload = b"\x03\xe8"
        close_masked = bytes(value ^ close_mask[index % 4] for index, value in enumerate(close_payload))
        connection.sendall(bytes((0x88, 0x80 | len(close_payload))) + close_mask + close_masked)
        reader.read(2)
        reader.close()
        connection.close()

    def test_loopback_websocket_rejects_non_loopback_origin(self):
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        connection.request("GET", "/websocket", headers={
            "Upgrade": "websocket", "Connection": "Upgrade",
            "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": key,
            "Origin": "https://public.example.test",
        })
        response = connection.getresponse()
        body = response.read()
        self.assertEqual(response.status, 400)
        self.assertIn(b"Invalid loopback WebSocket handshake", body)
        connection.close()

    def test_permissions_page_exposes_quiet_location_and_modal_fixtures(self):
        with urlopen(self.base + "/permissions", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "text/html")
        self.assertIn("<title>Site permission fixture</title>", page)
        self.assertIn('for="permission-draft"', page)
        self.assertIn('id="test-page-click" type="button">Test page click</button>', page)
        self.assertIn("RUNE_CEF_CLICK ", page)
        self.assertIn('href="#permission-state">Jump to permission status</a>', page)
        self.assertIn("Request location", page)
        self.assertIn("Schedule location request", page)
        self.assertIn("setTimeout(() => requestLocation(false), 3000)", page)
        self.assertIn("navigator.geolocation.getCurrentPosition", page)
        self.assertIn("RUNE_CEF_PERMISSION_REQUEST ", page)
        self.assertIn("RUNE_CEF_PERMISSION_RESULT ", page)
        self.assertIn("const documentId = crypto.randomUUID()", page)
        self.assertIn("document_id: documentId", page)
        self.assertIn("trusted_trigger: trusted", page)
        self.assertIn("const origin = location.origin", page)
        self.assertIn("Schedule alert", page)
        self.assertIn("Request test sign-in", page)
        self.assertIn("fetch('/auth', {credentials: 'omit', cache: 'no-store'})", page)
        self.assertNotIn("position.coords", page)
        self.assertNotIn("latitude", page.lower())
        self.assertNotIn("longitude", page.lower())

    def test_permissions_loading_variant_keeps_resource_pending_for_stop_case(self):
        with urlopen(self.base + "/permissions?loading=1", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
        self.assertIn("Request location", page)
        self.assertIn('id="permission-pending-load"', page)
        self.assertIn('src="/slow-resource"', page)

    def test_media_permissions_route_requests_only_selected_tracks_and_stops_explicitly(self):
        with urlopen(self.base + "/media-permissions", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "text/html")
        self.assertIn("<title>Local media permissions fixture</title>", page)
        self.assertIn("<button id=\"request-camera\" type=\"button\">Request camera</button>", page)
        self.assertNotIn("Frame A request camera", page)
        for label in ("Request camera", "Request microphone", "Request camera and microphone",
                      "Schedule combined request", "Stop media", "Test page click"):
            self.assertIn(label, page)
        self.assertIn("navigator.mediaDevices.getUserMedia(constraints)", page)
        self.assertIn("track.stop()", page)
        self.assertIn("activeStreams.clear()", page)
        self.assertIn("RUNE_CEF_MEDIA_REQUEST ", page)
        self.assertIn("RUNE_CEF_MEDIA_RESULT ", page)
        self.assertIn("RUNE_CEF_MEDIA_STOPPED ", page)
        self.assertIn("document_id: documentId", page)
        self.assertIn("requested_kinds", page)
        self.assertIn("setTimeout(() => requestMedia(['audio', 'video'], false), 3000)", page)
        self.assertIn("if (event.isTrusted) requestMedia", page)
        self.assertIn("trusted_trigger: trusted", page)
        self.assertIn("navigator.permissions.query({name})", page)
        self.assertIn('href="#media-result">Jump to media result</a>', page)
        self.assertIn('href="/page/a">Open Page A to test navigation</a>', page)
        self.assertIn("RUNE_CEF_INPUT ", page)
        self.assertIn("RUNE_CEF_CLICK ", page)
        for forbidden in ("enumerateDevices", "deviceId", "MediaRecorder", "fetch(", "XMLHttpRequest"):
            self.assertNotIn(forbidden, page)

    def test_media_permissions_loading_variant_uses_existing_pending_resource(self):
        with urlopen(self.base + "/media-permissions?loading=1", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
        self.assertIn("Request camera and microphone", page)
        self.assertIn('id="media-permission-pending-load"', page)
        self.assertIn('src="/slow-resource"', page)

    def test_media_frames_page_uses_two_loopback_origins_and_bounded_trusted_controls(self):
        with urlopen(self.base + "/media-frames", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "text/html")
        self.assertIn('`http://127.0.0.1:${port}/media-permissions?frame=a`', page)
        self.assertIn('`http://localhost:${port}/media-permissions?frame=b`', page)
        self.assertIn('title="Frame A media permissions" allow="camera; microphone"', page)
        self.assertIn('title="Frame B media permissions" allow="camera; microphone"', page)
        for label in ("Remove Frame A", "Restore Frame A", "Navigate Frame A same origin",
                      "Navigate Frame A cross origin", "Fragment Frame A", "Schedule remove Frame A"):
            self.assertIn(label, page)
        self.assertIn("RUNE_CEF_MEDIA_FRAME_ACTION ", page)
        self.assertIn("trusted_trigger: trustedTrigger", page)
        self.assertIn("setTimeout(() => removeFrameA('remove-frame-a', false), 6000)", page)
        self.assertIn("['127.0.0.1', 'localhost'].includes(url.hostname)", page)
        self.assertNotIn("prompt(", page)
        self.assertNotIn("getUserMedia", page)

    def test_embedded_media_page_names_each_frame_and_reports_label(self):
        for frame_label, host in (("a", "127.0.0.1"), ("b", "localhost")):
            url = f"http://{host}:{self.port}/media-permissions?frame={frame_label}"
            with urlopen(url, timeout=2) as response:
                page = response.read().decode("utf-8")
                self.assertEqual(response.status, 200)
            expected = frame_label.upper()
            self.assertIn("document.title = `Frame ${frameLabel} media permissions fixture`", page)
            self.assertIn("textContent = `Frame ${frameLabel} request camera`", page)
            self.assertIn("const frameMetadata = frameLabel ? {frame_label: frameLabel} : {}", page)
            self.assertIn("requested_kinds: requestedKinds,", page)
            self.assertIn("...frameMetadata", page)
            self.assertNotIn("enumerateDevices", page)
            self.assertNotIn("MediaRecorder", page)

    def test_download_is_static_attachment(self):
        with urlopen(self.base + "/download", timeout=2) as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get("Content-Disposition"), 'attachment; filename="fixture-download.txt"')
            self.assertEqual(response.read(), b"Disposable local download fixture. No real data.\n")

    def test_download_lifecycle_page_has_only_stable_trusted_download_links(self):
        with urlopen(self.base + "/download-lifecycle", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "text/html")
        self.assertIn('data-case="cancel-slow" href="/download/slow">Start slow cancellable download</a>', page)
        self.assertIn('data-case="interrupted" href="/download/interrupted">Start interrupted download</a>', page)
        self.assertIn("RUNE_CEF_DOWNLOAD_LIFECYCLE_CLICK ", page)
        self.assertIn("if (event.isTrusted && link)", page)
        self.assertNotIn("fetch(", page)
        self.assertNotIn("XMLHttpRequest", page)

    def test_slow_cancellable_download_has_deterministic_prefix_and_bounded_shutdown(self):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        connection.request("GET", "/download/slow")
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        self.assertEqual(response.getheader("Content-Disposition"),
                         'attachment; filename="fixture-cancel.bin"')
        self.assertEqual(int(response.getheader("Content-Length")), DOWNLOAD_LIFECYCLE_BYTES)
        expected = DOWNLOAD_PATTERN * (DOWNLOAD_LIFECYCLE_CHUNK_BYTES // len(DOWNLOAD_PATTERN))
        self.assertEqual(response.read(DOWNLOAD_LIFECYCLE_CHUNK_BYTES), expected)
        response.close()
        connection.close()

        server = FixtureServer(("127.0.0.1", 0), FixtureHandler)
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        cancel_connection = http.client.HTTPConnection("127.0.0.1", server.server_address[1], timeout=3)
        cancel_connection.request("GET", "/download/slow")
        cancel_response = cancel_connection.getresponse()
        self.assertEqual(cancel_response.read(DOWNLOAD_LIFECYCLE_CHUNK_BYTES), expected)
        cancel_response.close()
        cancel_connection.close()
        started = time.monotonic()
        server.shutdown()
        server.server_close()
        server_thread.join(timeout=2)
        self.assertFalse(server_thread.is_alive())
        self.assertLess(time.monotonic() - started, 1.5)

    def test_interrupted_download_is_content_length_truncated_at_known_prefix(self):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        connection.request("GET", "/download/interrupted")
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        self.assertEqual(response.getheader("Content-Disposition"),
                         'attachment; filename="fixture-interrupted.bin"')
        self.assertEqual(int(response.getheader("Content-Length")), DOWNLOAD_INTERRUPTED_ADVERTISED_BYTES)
        prefix = DOWNLOAD_PATTERN * (DOWNLOAD_INTERRUPTED_PREFIX_BYTES // len(DOWNLOAD_PATTERN))
        with self.assertRaises(http.client.IncompleteRead) as caught:
            response.read()
        self.assertEqual(caught.exception.partial, prefix)
        self.assertEqual(len(caught.exception.partial), DOWNLOAD_INTERRUPTED_PREFIX_BYTES)
        connection.close()

    def test_download_fixture_page_has_stable_trusted_click_cases(self):
        with urlopen(self.base + "/downloads", timeout=2) as response:
            page = response.read().decode("utf-8")
        for case, href in (("ascii-first", "/download"), ("ascii-repeat", "/download"),
                           ("redirect", "/download/redirect"), ("unicode", "/download/unicode"),
                           ("unknown", "/download/unknown"), ("large", "/download/large")):
            self.assertIn(f'data-case="{case}" href="{href}"', page)
        self.assertIn("RUNE_CEF_DOWNLOAD_FIXTURE_CLICK ", page)
        self.assertIn("if (event.isTrusted && link)", page)

    def test_pdf_journey_landing_and_inline_attachment_routes(self):
        with urlopen(self.base + "/pdf-journey", timeout=2) as response:
            page = response.read().decode("utf-8")
            self.assertEqual(response.headers.get_content_type(), "text/html")
        self.assertIn('data-case="inline" href="/pdf-fixture.pdf"', page)
        self.assertIn('data-case="attachment" href="/pdf-fixture-download"', page)
        self.assertIn("event.isTrusted && link", page)

        expected_hash = "6d4d23a611b26d2e3e99a66270581d0f4eff3d4ef15a2ff43dc26030f85ab21f"
        self.assertEqual(hashlib.sha256(PDF_FIXTURE_BODY).hexdigest(), expected_hash)
        inline_body = None
        for path, disposition in (("/pdf-fixture.pdf", "inline"),
                                  ("/pdf-fixture-download", "attachment")):
            with urlopen(self.base + path, timeout=2) as response:
                self.assertEqual(response.status, 200)
                self.assertEqual(response.headers.get_content_type(), "application/pdf")
                self.assertEqual(response.headers.get("Content-Disposition"),
                                 f'{disposition}; filename="fixture-journey.pdf"')
                self.assertEqual(int(response.headers["Content-Length"]), len(PDF_FIXTURE_BODY))
                body = response.read()
            self.assertEqual(body, PDF_FIXTURE_BODY)
            if inline_body is None:
                inline_body = body
            else:
                self.assertEqual(body, inline_body)

        self.assertTrue(PDF_FIXTURE_BODY.startswith(b"%PDF-1.4"))
        self.assertIn(b"/Count 3", PDF_FIXTURE_BODY)
        for phrase in (b"PDF Journey - Page 1 of 3", b"PDF Journey - Page 2 of 3",
                       b"PDF Journey - Page 3 of 3"):
            self.assertIn(phrase, PDF_FIXTURE_BODY)
        self.assertIn(b"http://127.0.0.1:18796/page/a?pdf-return=1", PDF_FIXTURE_BODY)

        pdfinfo = shutil.which("pdfinfo")
        if pdfinfo:
            with tempfile.NamedTemporaryFile(suffix=".pdf") as document:
                document.write(PDF_FIXTURE_BODY)
                document.flush()
                parsed = subprocess.run([pdfinfo, document.name], capture_output=True,
                                        check=True, timeout=5, text=True)
            self.assertIn("Pages:           3", parsed.stdout)

    def test_ascii_duplicate_and_redirect_downloads(self):
        results = []
        for _ in range(2):
            with urlopen(self.base + "/download", timeout=2) as response:
                results.append(response.read())
                self.assertEqual(response.status, 200)
                self.assertEqual(response.headers.get("Content-Disposition"),
                                 'attachment; filename="fixture-download.txt"')
        self.assertEqual(results, [DOWNLOAD_BODY, DOWNLOAD_BODY])
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=2)
        connection.request("GET", "/download/redirect")
        response = connection.getresponse()
        self.assertEqual(response.status, 302)
        self.assertEqual(response.getheader("Location"), "/download")
        self.assertEqual(response.read(), b"")
        connection.close()

    def test_unicode_download_uses_rfc5987_filename(self):
        with urlopen(self.base + "/download/unicode", timeout=2) as response:
            self.assertEqual(response.status, 200)
            disposition = response.headers.get("Content-Disposition", "")
            self.assertIn("filename*=UTF-8''caf%C3%A9-%E6%97%A5%E6%9C%AC.txt", disposition)
            self.assertEqual(int(response.headers["Content-Length"]), len(DOWNLOAD_BODY))
            self.assertEqual(response.read(), DOWNLOAD_BODY)

    def test_unknown_length_download_is_http10_close_delimited_and_deterministic(self):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        connection.request("GET", "/download/unknown")
        response = connection.getresponse()
        body = response.read()
        connection.close()
        self.assertEqual(response.status, 200)
        self.assertEqual(response.version, 10)
        self.assertIsNone(response.getheader("Content-Length"))
        self.assertIsNone(response.getheader("Transfer-Encoding"))
        self.assertEqual(len(body), DOWNLOAD_UNKNOWN_BYTES)
        self.assertEqual(hashlib.sha256(body).hexdigest(),
                         "7daca2095d0438260fa849183dfc67faa459fdf4936e1bc91eec6b281b27e4c2")

    def test_large_download_stream_is_bounded_and_deterministic(self):
        with urlopen(self.base + "/download/large", timeout=4) as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get("Content-Disposition"),
                             'attachment; filename="fixture-large.bin"')
            self.assertEqual(int(response.headers["Content-Length"]), DOWNLOAD_LARGE_BYTES)
            digest = hashlib.sha256()
            size = 0
            while chunk := response.read(8192):
                digest.update(chunk)
                size += len(chunk)
        self.assertEqual(size, DOWNLOAD_LARGE_BYTES)
        self.assertEqual(digest.hexdigest(),
                         "91d3beb88a9b2f778a6c44a1c53b63d3c79931845a9aef84b3fb414610bd1938")
        self.assertEqual(DOWNLOAD_PATTERN, bytes(range(256)))

    def test_basic_auth_challenge_then_synthetic_credentials(self):
        with self.assertRaises(HTTPError) as caught:
            urlopen(self.base + "/auth", timeout=2)
        self.assertEqual(caught.exception.code, 401)
        self.assertIn("Basic realm=", caught.exception.headers.get("WWW-Authenticate", ""))
        request = Request(self.base + "/auth", headers={"Authorization": "Basic Zml4dHVyZTpmaXh0dXJl"})
        with urlopen(request, timeout=2) as response:
            self.assertEqual(response.status, 200)
            accepted_page = response.read()
        self.assertIn(b"Basic authentication accepted", accepted_page)
        self.assertIn(b'console.log("RUNE_CEF_AUTH_FIXTURE_ACCEPTED")', accepted_page)

    def test_basic_auth_rejection_repeats_challenge_without_reflecting_credentials(self):
        authorization = "Basic " + base64.b64encode(b"fixture:fixture").decode("ascii")
        status, challenge_headers, challenge_body = self.request("GET", "/auth-reject")
        self.assertEqual(status, 401)
        self.assertIn(f'realm="{fixture_server.AUTH_REJECT_REALM}"',
                      challenge_headers.get("WWW-Authenticate", ""))
        self.assertEqual(challenge_body, b"")
        status, retry_headers, retry_body = self.request(
            "GET", "/auth-reject", headers={"Authorization": authorization})
        self.assertEqual(status, 401)
        self.assertIn(f'realm="{fixture_server.AUTH_REJECT_REALM}"',
                      retry_headers.get("WWW-Authenticate", ""))
        self.assertEqual(retry_body, b"")
        self.assertNotIn("Set-Cookie", retry_headers)
        self.assertNotIn(b"fixture:fixture", retry_body)
        self.assertNotIn(authorization.encode("ascii"), retry_body)

    def test_basic_auth_delayed_challenge_is_fixed_and_success_uses_same_fixture_pair(self):
        authorization = "Basic " + base64.b64encode(b"fixture:fixture").decode("ascii")
        sleeps = []
        with patch.object(fixture_server.time, "sleep", side_effect=sleeps.append):
            status, headers, body = self.request("GET", "/auth-delayed")
        self.assertEqual(status, 401)
        self.assertEqual(sleeps, [fixture_server.AUTH_DELAY_SECONDS])
        self.assertIn(f'realm="{fixture_server.AUTH_DELAYED_REALM}"',
                      headers.get("WWW-Authenticate", ""))
        self.assertEqual(body, b"")

        with patch.object(fixture_server.time, "sleep", side_effect=AssertionError("unexpected delay")):
            status, headers, body = self.request(
                "GET", "/auth-delayed", headers={"Authorization": authorization})
        self.assertEqual(status, 200)
        self.assertNotIn("Set-Cookie", headers)
        self.assertIn(b"Basic authentication accepted", body)

    def test_upload_reports_file_metadata_without_echoing_content_and_enforces_limit(self):
        file_content = b"disposable synthetic content"
        payload = (b"--fixture-boundary\r\n"
                   b'Content-Disposition: form-data; name="file"; filename*=utf-8\'\'caf%C3%A9.txt\r\n'
                   b"Content-Type: text/plain\r\n\r\n"
                   + file_content + b"\r\n"
                   b"--fixture-boundary--\r\n")
        request = Request(self.base + "/upload", data=payload, method="POST",
                          headers={"Content-Type": "multipart/form-data; boundary=fixture-boundary"})
        with urlopen(request, timeout=2) as response:
            result = response.read()
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "application/json")
        decoded = json.loads(result)
        self.assertEqual(decoded, {"files": [{
            "filename": "café.txt",
            "byte_count": len(file_content),
            "sha256": hashlib.sha256(file_content).hexdigest(),
        }]})
        self.assertNotIn(file_content, result)

        multiple_content = [("first.txt", b"first disposable file"), ("second.txt", b"second file")]
        boundary = b"multi-boundary"
        parts = []
        for filename, content in multiple_content:
            parts.extend([
                b"--" + boundary + b"\r\n",
                f'Content-Disposition: form-data; name="files"; filename="{filename}"\r\n'.encode("ascii"),
                b"Content-Type: text/plain\r\n\r\n",
                content,
                b"\r\n",
            ])
        parts.append(b"--" + boundary + b"--\r\n")
        multi_payload = b"".join(parts)
        multi_request = Request(self.base + "/upload", data=multi_payload, method="POST",
                                headers={"Content-Type": "multipart/form-data; boundary=multi-boundary"})
        with urlopen(multi_request, timeout=2) as response:
            multi_result = json.loads(response.read())
        self.assertEqual(multi_result["files"], [
            {"filename": filename, "byte_count": len(content), "sha256": hashlib.sha256(content).hexdigest()}
            for filename, content in multiple_content
        ])
        self.assertNotIn(b"first disposable file", json.dumps(multi_result).encode())

        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=2)
        connection.request("POST", "/upload", body=None, headers={"Content-Length": str(MAX_UPLOAD_BYTES + 1)})
        response = connection.getresponse()
        self.assertEqual(response.status, 413)
        response.read()
        connection.close()

    def test_malformed_multipart_is_rejected(self):
        payload = b"--incomplete\r\nContent-Disposition: form-data; name=\"file\"; filename=\"x.txt\"\r\n\r\ncontent"
        request = Request(self.base + "/upload", data=payload, method="POST",
                          headers={"Content-Type": "multipart/form-data; boundary=not-the-boundary"})
        with self.assertRaises(HTTPError) as caught:
            urlopen(request, timeout=2)
        self.assertEqual(caught.exception.code, 400)
        self.assertEqual(json.loads(caught.exception.read()), {"error": "Malformed multipart upload"})

    def test_unknown_path_does_not_serve_files(self):
        with self.assertRaises(HTTPError) as caught:
            urlopen(self.base + "/../../fixture_server.py", timeout=2)
        self.assertEqual(caught.exception.code, 404)
        self.assertNotIn(b"class FixtureHandler", caught.exception.read())

    def test_slow_fixture_routes_reference_resource_and_return_valid_image(self):
        with urlopen(self.base + "/slow", timeout=2) as response:
            page = response.read()
        self.assertIn(b'<img src="/slow-resource"', page)

        calls = []
        with patch.object(fixture_server.time, "sleep", side_effect=lambda seconds: calls.append(seconds)):
            with urlopen(self.base + "/slow-resource", timeout=2) as response:
                self.assertEqual(response.status, 200)
                self.assertEqual(response.headers.get("Content-Type"), "image/svg+xml")
                image = response.read()
        self.assertEqual(calls, [30])
        self.assertIn(b"<svg", image)

    def test_auth_session_page_is_fixed_loopback_form_without_control_hints(self):
        status, headers, body = self.request("GET", "/auth-session")
        page = body.decode("utf-8")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertIn("<title>Account session fixture</title>", page)
        self.assertIn('data-session-state="signed-out"', page)
        self.assertIn('id="login-form" action="/auth-session/login" method="post"', page)
        self.assertIn('id="login-username" name="username" value="fixture-account" readonly', page)
        self.assertIn(f'value="{FIXTURE_PASSWORD}" readonly', page)
        self.assertIn('id="logout-form" action="/auth-session/logout" method="post"', page)
        self.assertIn('id="expire-form" action="/auth-session/expire" method="post"', page)
        self.assertIn('id="oauth-open" type="button"', page)
        self.assertIn(f'href="/auth-session/oauth/start?client={FIXTURE_CLIENT}"', page)
        self.assertIn("RUNE_CEF_AUTH_SESSION_ACTION ", page)
        self.assertIn("RUNE_CEF_AUTH_SESSION_OAUTH_RESULT ", page)
        self.assertIn("if (!event.isTrusted) return;", page)
        self.assertIn("window.open(", page)
        self.assertIn("location.origin", page)
        for forbidden in ("/control/", AUTH_CONTROL_HEADER, CONTROL_TOKEN, "reset",
                          "setTimeout", "setInterval", "XMLHttpRequest", "fetch(",
                          "http://", "https://"):
            self.assertNotIn(forbidden, page)

    def test_vg16_storage_fixture_seeds_durable_cookie_and_checks_storage(self):
        status, headers, body = self.request("GET", "/vg16/storage/seed")
        self.assertEqual(status, 200)
        self.assertIn("Max-Age=31536000", headers["Set-Cookie"])
        self.assertIn(f"{fixture_server.VG16_DURABLE_COOKIE}=", headers["Set-Cookie"])
        self.assertIn("localStorage.setItem", body.decode("utf-8"))

        cookie = self.cookie_pair(headers["Set-Cookie"])
        status, _, body = self.request("GET", "/vg16/storage/check", headers={"Cookie": cookie})
        self.assertEqual(status, 200)
        page = body.decode("utf-8")
        self.assertIn("Durable cookie present", page)
        self.assertIn("Local storage present", page)
        self.assertIn("localStorage.getItem", page)
        self.assertIn("RUNE_CEF_VG16_STORAGE_CHECK", page)

    def test_profile_storage_fixture_is_user_driven_and_uses_local_same_origin_routes(self):
        status, headers, body = self.request("GET", "/profile-storage")
        page = body.decode("utf-8")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertIn('<label for="profile-value">Profile value</label>', page)
        self.assertIn('id="profile-value" name="value"', page)
        self.assertIn("Save profile state", page)
        self.assertIn("Refresh profile state", page)
        self.assertIn("Server cookie: unset", page)
        self.assertIn("Local storage: unset", page)
        self.assertIn('localStorage.setItem(STORAGE_KEY, value)', page)
        self.assertIn('fetch("/profile-storage/state"', page)
        self.assertNotIn("/control/", page)
        self.assertNotIn("http://", page)
        self.assertNotIn("https://", page)

    def test_profile_storage_cookie_round_trip_is_http_only_and_server_state_is_stateless(self):
        status, _, body = self.request("GET", "/profile-storage/state")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"value": None})

        status, headers, body = self.request(
            "POST", "/profile-storage/state", json.dumps({"value": "profile_A-1"}),
            {"Content-Type": "application/json"})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"saved": True})
        cookie = headers["Set-Cookie"]
        self.assertIn(f"{fixture_server.PROFILE_STORAGE_COOKIE}=profile_A-1", cookie)
        self.assertIn("Max-Age=86400", cookie)
        self.assertIn("Path=/", cookie)
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=Lax", cookie)
        self.assertNotIn("Secure", cookie)

        status, _, body = self.request("GET", "/profile-storage/state")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"value": None}, "server must not keep a parallel profile store")
        status, _, body = self.request("GET", "/profile-storage/state", headers={
            "Cookie": self.cookie_pair(cookie),
        })
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"value": "profile_A-1"})

        status, headers, _ = self.request(
            "POST", "/profile-storage/state", json.dumps({"value": "profile_B-2"}),
            {"Content-Type": "application/json"})
        self.assertEqual(status, 200)
        second_cookie = self.cookie_pair(headers["Set-Cookie"])
        for cookie_header, expected in ((self.cookie_pair(cookie), "profile_A-1"),
                                        (second_cookie, "profile_B-2")):
            status, _, body = self.request("GET", "/profile-storage/state", headers={
                "Cookie": cookie_header,
            })
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(body), {"value": expected})

    def test_profile_storage_route_validates_markers_and_supports_cookie_clear(self):
        for value in ("bad value", "../escape", "x" * 65, 12, False):
            status, headers, body = self.request(
                "POST", "/profile-storage/state", json.dumps({"value": value}),
                {"Content-Type": "application/json"})
            self.assertEqual(status, 400, value)
            self.assertNotIn("Set-Cookie", headers)
            self.assertIn(b"Profile value", body)

        status, headers, _ = self.request(
            "POST", "/profile-storage/state", b'{"value":null}',
            {"Content-Type": "application/json"})
        self.assertEqual(status, 200)
        self.assertIn(f"{fixture_server.PROFILE_STORAGE_COOKIE}=; Max-Age=0", headers["Set-Cookie"])
        self.assertIn("HttpOnly", headers["Set-Cookie"])

    def test_profile_storage_route_bounds_body_and_rejects_invalid_json(self):
        status, _, _ = self.request("POST", "/profile-storage/state", b"not-json",
                                    {"Content-Type": "application/json"})
        self.assertEqual(status, 400)
        status, _, body = self.request("POST", "/profile-storage/state",
                                       b" " * (fixture_server.PROFILE_STORAGE_BODY_LIMIT + 1),
                                       {"Content-Type": "application/json"})
        self.assertEqual(status, 413)
        self.assertIn(b"too large", body)

    def test_auth_session_login_sets_disposable_cookie_and_marker(self):
        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        self.assertEqual(headers["Location"], "/auth-session")
        set_cookie = headers["Set-Cookie"]
        self.assertIn(f"{AUTH_SESSION_COOKIE}=fixture-session-1", set_cookie)
        self.assertIn("HttpOnly", set_cookie)
        self.assertIn("SameSite=Lax", set_cookie)
        self.assertNotIn("Secure", set_cookie)

        state = self.control_state()
        self.assertEqual(state["revision"], 1)
        self.assertEqual(state["active_session"], "fixture-session-1")
        self.assertEqual([entry["action"] for entry in state["audit"]], ["login"])
        record = state["sessions"][0]
        self.assertEqual(record["state"], "active")
        self.assertEqual(record["account"], FIXTURE_ACCOUNT)
        self.assertEqual(record["expiry_mode"], "explicit")
        self.assertIsNone(record["expires_at"])
        self.assertEqual(record["cookie_value"], "fixture-session-1")

        status, _, body = self.request("GET", "/auth-session",
                                       headers={"Cookie": self.cookie_pair(set_cookie)})
        page = body.decode("utf-8")
        self.assertEqual(status, 200)
        self.assertIn('data-session-state="active"', page)
        self.assertIn("Fixture Account", page)

    def test_auth_session_login_rejects_bad_credentials_and_repeat_login_without_mutation(self):
        before = self.control_state()
        status, headers, body = self.login(password="wrong-fixture-password")
        self.assertEqual(status, 403)
        self.assertNotIn("Set-Cookie", headers)
        self.assertEqual(json.loads(body), {"error": "Invalid disposable fixture credentials"})
        self.assertEqual(self.control_state(), before)
        self.assertNotIn(b"wrong-fixture-password", body)

        status, _, _ = self.login()
        self.assertEqual(status, 303)
        after_first = self.control_state()
        status, headers, body = self.login()
        self.assertEqual(status, 409)
        self.assertNotIn("Set-Cookie", headers)
        self.assertEqual(json.loads(body), {"error": "A fixture session is already active"})
        self.assertEqual(self.control_state(), after_first)

    def test_auth_session_logout_clears_cookie_and_ends_only_that_session(self):
        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        cookie = self.cookie_pair(headers["Set-Cookie"])

        status, headers, _ = self.logout(cookie)
        self.assertEqual(status, 303)
        self.assertEqual(headers["Location"], "/auth-session")
        self.assertIn(f"{AUTH_SESSION_COOKIE}=;", headers["Set-Cookie"])
        self.assertIn("Max-Age=0", headers["Set-Cookie"])

        state = self.control_state()
        self.assertIsNone(state["active_session"])
        self.assertEqual(state["sessions"][0]["state"], "logged-out")
        self.assertTrue(state["sessions"][0]["cookie_cleared"])
        self.assertEqual([entry["action"] for entry in state["audit"]], ["login", "logout"])
        revision = state["revision"]

        status, headers, _ = self.logout(cookie)
        self.assertEqual(status, 409)
        self.assertNotIn("Set-Cookie", headers)
        self.assertEqual(self.control_state()["revision"], revision)

        status, _, body = self.request("GET", "/auth-session", headers={"Cookie": cookie})
        self.assertIn('data-session-state="logged-out"', body.decode("utf-8"))

    def test_auth_session_expiry_is_explicit_and_clock_free(self):
        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        cookie = self.cookie_pair(headers["Set-Cookie"])

        status, headers, _ = self.expire(cookie)
        self.assertEqual(status, 303)
        self.assertNotIn("Set-Cookie", headers)
        state = self.control_state()
        record = state["sessions"][0]
        self.assertEqual(record["state"], "expired")
        self.assertEqual(record["expired_by"], "explicit-fixture-action")
        self.assertEqual(record["expiry_mode"], "explicit")
        self.assertIsNone(record["expires_at"])
        self.assertFalse(record["cookie_cleared"])
        self.assertFalse(state["wall_clock_expiry"])
        self.assertEqual([entry["action"] for entry in state["audit"]], ["login", "expire"])
        revision = state["revision"]

        status, _, _ = self.expire(cookie)
        self.assertEqual(status, 409)
        self.assertEqual(self.control_state()["revision"], revision)

        status, _, body = self.request("GET", "/auth-session", headers={"Cookie": cookie})
        page = body.decode("utf-8")
        self.assertIn('data-session-state="expired"', page)
        self.assertIn("Expire server-side session now", page)

    def test_auth_session_oauth_requires_active_loopback_session(self):
        status, _, _ = self.oauth_start(None)
        self.assertEqual(status, 409)
        self.assertEqual(self.control_state()["revision"], 0)

        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        cookie = self.cookie_pair(headers["Set-Cookie"])
        before = self.control_state()

        status, _, _ = self.oauth_start(cookie, client="unknown-fixture-client")
        self.assertEqual(status, 400)
        self.assertEqual(self.control_state(), before)

        status, _, _ = self.oauth_start(cookie, host=f"example.com:{self.port}")
        self.assertEqual(status, 400)
        self.assertEqual(self.control_state(), before)

        status, _, body = self.oauth_start(cookie)
        self.assertEqual(status, 200)
        self.assertIn(b"Fixture OAuth consent", body)
        self.assertIn(b'data-action="oauth-approve"', body)
        self.assertIn(f"fixture-oauth-request-1".encode(), body)
        self.assertIn(b"fixture-oauth-nonce-1", body)
        self.assertNotIn(b"http://", body)
        self.assertNotIn(b"https://", body)

    def test_auth_session_oauth_approve_is_nonce_bound_and_single_use(self):
        status, headers, _ = self.login()
        self.assertEqual(status, 303)
        cookie = self.cookie_pair(headers["Set-Cookie"])
        status, _, consent = self.oauth_start(cookie)
        self.assertEqual(status, 200)
        path = self.approve_path(consent.decode("utf-8"))

        pending = self.control_state()
        status, _, _ = self.oauth_approve(cookie, path.replace("fixture-oauth-nonce-1",
                                                               "fixture-oauth-nonce-9"))
        self.assertEqual(status, 403)
        self.assertEqual(self.control_state(), pending)

        status, headers, _ = self.oauth_approve(cookie, path)
        self.assertEqual(status, 303)
        self.assertIn("/auth-session/oauth/complete?request=fixture-oauth-request-1"
                      "&grant=fixture-grant-1", headers["Location"])

        state = self.control_state()
        self.assertEqual(state["oauth_requests"][0]["state"], "approved")
        self.assertNotIn("nonce", state["oauth_requests"][0])
        self.assertEqual(state["grants"], [{
            "grant_id": "fixture-grant-1",
            "request_id": "fixture-oauth-request-1",
            "client": FIXTURE_CLIENT,
            "account": FIXTURE_ACCOUNT,
            "scopes": [FIXTURE_SCOPE],
            "origin_scheme": "http",
            "origin_host": "127.0.0.1",
        }])
        self.assertEqual([entry["action"] for entry in state["audit"]],
                         ["login", "oauth-start", "oauth-approve"])
        revision = state["revision"]

        status, _, body = self.oauth_approve(cookie, path)
        self.assertEqual(status, 409)
        self.assertEqual(self.control_state()["revision"], revision)

        status, _, body = self.request("GET", headers["Location"])
        self.assertEqual(status, 200)
        self.assertIn(b'id="oauth-grant">fixture-grant-1', body)
        self.assertIn(b"window.opener.postMessage", body)
        for forbidden in (b"/control/", b"fixture-control-token", b"reset"):
            self.assertNotIn(forbidden, body)

    def test_auth_session_oauth_approval_rejected_after_session_ends(self):
        for action in (self.logout, self.expire):
            with self.subTest(action=action.__name__):
                self.server.auth_state.reset()
                status, headers, _ = self.login()
                self.assertEqual(status, 303)
                cookie = self.cookie_pair(headers["Set-Cookie"])
                status, _, consent = self.oauth_start(cookie)
                self.assertEqual(status, 200)
                path = self.approve_path(consent.decode("utf-8"))
                status, _, _ = action(cookie)
                self.assertEqual(status, 303)
                before = self.control_state()

                status, _, _ = self.oauth_approve(cookie, path)
                self.assertEqual(status, 409)
                self.assertEqual(self.control_state(), before)
                self.assertFalse(self.control_state()["grants"])

    def test_auth_session_control_routes_require_out_of_band_token(self):
        status, _, _ = self.login()
        self.assertEqual(status, 303)
        state_before = self.control_state()

        for headers in ({}, {AUTH_CONTROL_HEADER: "wrong-fixture-control-token"}):
            status, _, body = self.request("GET", "/control/auth-session/state",
                                           headers=headers)
            self.assertEqual(status, 401)
            self.assertEqual(json.loads(body), {"error": "fixture control token required"})
            status, _, _ = self.request("POST", "/control/auth-session/reset", b"", headers)
            self.assertEqual(status, 401)
        self.assertEqual(self.control_state(), state_before)

        status, _, body = self.control_reset()
        self.assertEqual(status, 200)
        reset = json.loads(body)
        self.assertEqual(reset["revision"], 0)
        self.assertEqual(reset["sessions"], [])
        self.assertIsNone(reset["active_session"])
        self.assertEqual(reset["unrelated"], state_before["unrelated"])
        self.assertEqual(reset["accounts"], state_before["accounts"])

    def test_auth_session_unknown_cookie_never_authenticates(self):
        forged = f"{AUTH_SESSION_COOKIE}=fixture-session-99"
        status, _, body = self.request("GET", "/auth-session", headers={"Cookie": forged})
        self.assertEqual(status, 200)
        self.assertIn('data-session-state="unknown"', body.decode("utf-8"))
        self.assertEqual(self.control_state()["revision"], 0)

        status, _, _ = self.oauth_start(forged)
        self.assertEqual(status, 409)
        self.assertEqual(self.control_state()["revision"], 0)

    def test_auth_session_golden_sequence_is_byte_for_byte_deterministic(self):
        first = self.golden_sequence()
        self.server.auth_state.reset()
        second = self.golden_sequence()
        self.assertEqual(first, second)
        self.assertEqual([entry["action"] for entry in first["audit"]],
                         ["login", "oauth-start", "oauth-approve", "logout", "login", "expire"])
        self.assertEqual([record["state"] for record in first["sessions"]],
                         ["logged-out", "expired"])
        self.assertEqual(first["grants"][0]["grant_id"], "fixture-grant-1")


if __name__ == "__main__":
    unittest.main()
