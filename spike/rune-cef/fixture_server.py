#!/usr/bin/env python3
"""Small loopback-only HTTP fixture for Rune/CEF navigation checks."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import argparse
import base64
from email import policy
from email.parser import BytesParser
import hashlib
import hmac
import html
import json
import re
import secrets
import ssl
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit

from fixture_tls import ensure_fixture_tls


ROOT = Path(__file__).resolve().parent
TLS_CACHE_DIR = ROOT / ".cache" / "fixture-tls"
TLS_CERT_PATH = TLS_CACHE_DIR / "tls-cert.pem"
TLS_KEY_PATH = TLS_CACHE_DIR / "tls-key.pem"
NAVIGATION_PAGE = (ROOT / "navigation-fixture.html").read_bytes()
BEFOREUNLOAD_PAGE = (ROOT / "beforeunload-fixture.html").read_bytes()
PERMISSIONS_PAGE = (ROOT / "permissions-fixture.html").read_bytes()
MEDIA_PERMISSIONS_PAGE = (ROOT / "media-permissions-fixture.html").read_bytes()
MEDIA_FRAMES_PAGE = (ROOT / "media-frames-fixture.html").read_text(encoding="utf-8")
DOWNLOADS_PAGE = (ROOT / "downloads-fixture.html").read_bytes()
DOWNLOAD_LIFECYCLE_PAGE = (ROOT / "download-lifecycle-fixture.html").read_bytes()
PDF_JOURNEY_PAGE = (ROOT / "pdf-fixture.html").read_bytes()
PDF_FIXTURE_BODY = (ROOT / "pdf-fixture.pdf").read_bytes()
CAPABILITIES_PAGE = (ROOT / "capabilities-fixture.html").read_text(encoding="utf-8")
AUTH_SESSION_PAGE = (ROOT / "auth-session-fixture.html").read_bytes()
PROFILE_STORAGE_PAGE = (ROOT / "profile-storage-fixture.html").read_bytes()
WEBSOCKET_PAGE = (ROOT / "websocket-fixture.html").read_bytes()
WEB_PLATFORM_PAGE = (ROOT / "web-platform-fixture.html").read_bytes()
WORKER_FIXTURE = (ROOT / "worker-fixture.js").read_bytes()
LEGACY_PAGE = ROOT / "fixture.html"
MAX_UPLOAD_BYTES = 1024 * 1024
DOWNLOAD_BODY = b"Disposable local download fixture. No real data.\n"
DOWNLOAD_STREAM_CHUNK_BYTES = 16 * 1024
DOWNLOAD_UNKNOWN_BYTES = 64 * 1024
DOWNLOAD_LARGE_BYTES = 2 * 1024 * 1024
DOWNLOAD_PATTERN = bytes(range(256))
DOWNLOAD_LIFECYCLE_BYTES = 8 * 1024 * 1024
DOWNLOAD_LIFECYCLE_CHUNK_BYTES = 16 * 1024
DOWNLOAD_LIFECYCLE_DELAY_SECONDS = 0.05
DOWNLOAD_INTERRUPTED_ADVERTISED_BYTES = 1024 * 1024
DOWNLOAD_INTERRUPTED_PREFIX_BYTES = 64 * 1024
UNKNOWN_DOWNLOAD_BODY = DOWNLOAD_PATTERN * (DOWNLOAD_UNKNOWN_BYTES // len(DOWNLOAD_PATTERN))
AUTH_BODY = (b'<!doctype html><meta charset="utf-8"><title>Basic auth fixture</title>'
             b'<h1>Basic authentication accepted</h1>'
             b'<script>console.log("RUNE_CEF_AUTH_FIXTURE_ACCEPTED")</script>')
EXPECTED_AUTH = "Basic " + base64.b64encode(b"fixture:fixture").decode("ascii")
AUTH_REJECT_REALM = "Rejected local fixture"
AUTH_DELAYED_REALM = "Delayed local fixture"
AUTH_DELAY_SECONDS = 6.0
PROFILE_STORAGE_COOKIE = "rune_profile_slot"
PROFILE_STORAGE_VALUE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
PROFILE_STORAGE_BODY_LIMIT = 4096

# Fixed, disposable, loopback-only account fixture values. These are intentionally
# published constants: they never correspond to a real account or secret.
FIXTURE_ACCOUNT = "fixture-account"
FIXTURE_PASSWORD = "disposable-fixture-password"
FIXTURE_DISPLAY_NAME = "Fixture Account"
OBSERVER_ACCOUNT = "observer-account"
FIXTURE_CLIENT = "fixture-client"
FIXTURE_SCOPE = "profile:read"
AUTH_SESSION_COOKIE = "rune_fixture_session"
AUTH_SESSION_COOKIE_ATTRIBUTES = "Path=/; HttpOnly; SameSite=Lax"
VG16_DURABLE_COOKIE = "rune_vg16_durable"
VG16_DURABLE_COOKIE_VALUE = "keep-durable-cookie"
VG16_STORAGE_KEY = "rune_vg16_storage"
AUTH_LOGIN_BODY_LIMIT = 4096
AUTH_BASELINE_MARKER = "RUNE_CEF_AUTH_SESSION_BASELINE"
AUTH_CONTROL_HEADER = "X-Rune-Fixture-Control"
AUTH_CONTROL_TOKEN_MARKER = "RUNE_CEF_FIXTURE_CONTROL_READY"
WEBSOCKET_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MAX_WEBSOCKET_FRAME_BYTES = 4096
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost"})

# Auth-session routes (all loopback, no external network):
#   GET  /auth-session                    server-rendered fixture page
#   GET  /vg16/storage/seed               seed a durable cookie + localStorage probe
#   GET  /vg16/storage/check              report whether both probes survived
#   POST /auth-session/login              fixed disposable credentials -> cookie marker
#   POST /auth-session/logout             clears the fixture cookie marker
#   POST /auth-session/expire             explicit, clock-free server-side expiry
#   GET  /auth-session/oauth/start        user-opened popup consent page
#   GET  /auth-session/oauth/approve      nonce-bound single-use consent link
#   GET  /auth-session/oauth/complete     loopback popup -> opener postMessage
# Out of band only (never referenced by any served page):
#   GET  /control/auth-session/state      final state, requires AUTH_CONTROL_HEADER
#   POST /control/auth-session/reset      reset, requires AUTH_CONTROL_HEADER


def _state_digest(value) -> str:
    encoded = json.dumps(value, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


class AuthSessionState:
    """Deterministic, wall-clock-free fixture account, session and OAuth state.

    Expiry is an explicit fixture action. No session carries a timestamp or a
    timer, so the same action sequence always produces the same state.
    """

    def __init__(self):
        self._lock = threading.Lock()
        self.reset()

    def reset(self) -> None:
        with self._lock:
            self.accounts = {
                FIXTURE_ACCOUNT: {
                    "state": "active",
                    "display_name": FIXTURE_DISPLAY_NAME,
                    "password_rotations": 0,
                },
                OBSERVER_ACCOUNT: {
                    "state": "active",
                    "display_name": "Observer Account",
                    "password_rotations": 0,
                },
            }
            self.sessions = []
            self.oauth_requests = []
            self.grants = []
            self.audit = []
            self.unrelated = {
                "theme": "fixture-light",
                "draft_notes": ["alpha", "beta"],
                "bookmark_count": 3,
                "observer_grants": 0,
            }

    def _active_session(self):
        for record in reversed(self.sessions):
            if record["state"] == "active":
                return record
        return None

    def _session_for_cookie(self, cookie_value):
        if not cookie_value:
            return None
        for record in self.sessions:
            if record["cookie_value"] == cookie_value:
                return record
        return None

    def _record(self, action, **details):
        self.audit.append({"revision": len(self.audit) + 1, "action": action, **details})

    def session_for_cookie(self, cookie_value):
        with self._lock:
            record = self._session_for_cookie(cookie_value)
            return None if record is None else dict(record)

    def login(self, username, password):
        with self._lock:
            if self._active_session() is not None:
                return "already-authenticated", None
            if not hmac.compare_digest(username or "", FIXTURE_ACCOUNT) or \
                    not hmac.compare_digest(password or "", FIXTURE_PASSWORD):
                return "invalid-credentials", None
            number = len(self.sessions) + 1
            marker = f"fixture-session-{number}"
            record = {
                "session_id": marker,
                "account": FIXTURE_ACCOUNT,
                "state": "active",
                "expiry_mode": "explicit",
                "expires_at": None,
                "cookie_name": AUTH_SESSION_COOKIE,
                "cookie_value": marker,
                "cookie_attributes": AUTH_SESSION_COOKIE_ATTRIBUTES,
                "cookie_cleared": False,
            }
            self.sessions.append(record)
            self._record("login", session_id=marker, account=FIXTURE_ACCOUNT)
            return "ok", dict(record)

    def logout(self, cookie_value):
        with self._lock:
            record = self._session_for_cookie(cookie_value)
            if record is None or record["state"] != "active":
                return "no-active-session", None
            record["state"] = "logged-out"
            record["cookie_cleared"] = True
            self._record("logout", session_id=record["session_id"], account=record["account"])
            return "ok", dict(record)

    def expire(self, cookie_value):
        with self._lock:
            record = self._session_for_cookie(cookie_value)
            if record is None or record["state"] != "active":
                return "no-active-session", None
            record["state"] = "expired"
            record["expired_by"] = "explicit-fixture-action"
            self._record("expire", session_id=record["session_id"], account=record["account"])
            return "ok", dict(record)

    def oauth_start(self, client, cookie_value, origin_host):
        with self._lock:
            if client != FIXTURE_CLIENT:
                return "unknown-client", None
            record = self._session_for_cookie(cookie_value)
            if record is None or record["state"] != "active":
                return "no-active-session", None
            if any(request["state"] == "pending" for request in self.oauth_requests):
                return "request-pending", None
            number = len(self.oauth_requests) + 1
            request = {
                "request_id": f"fixture-oauth-request-{number}",
                "client": client,
                "account": record["account"],
                "state": "pending",
                "scopes": [FIXTURE_SCOPE],
                "nonce": f"fixture-oauth-nonce-{number}",
                "origin_scheme": "http",
                "origin_host": origin_host,
            }
            self.oauth_requests.append(request)
            self._record("oauth-start", request_id=request["request_id"], client=client,
                         account=record["account"])
            # The caller renders the consent link, so it receives the one-time
            # nonce. Snapshots and the out-of-band state channel strip it.
            return "ok", dict(request)

    def oauth_approve(self, request_id, nonce, cookie_value):
        with self._lock:
            record = self._session_for_cookie(cookie_value)
            if record is None or record["state"] != "active":
                return "no-active-session", None, None
            request = next((item for item in self.oauth_requests
                            if item["request_id"] == request_id), None)
            if request is None:
                return "unknown-request", None, None
            if request["state"] != "pending":
                return "request-not-pending", None, None
            if not hmac.compare_digest(nonce or "", request["nonce"]):
                return "invalid-nonce", None, None
            if request["account"] != record["account"]:
                return "account-mismatch", None, None
            request["state"] = "approved"
            grant = {
                "grant_id": f"fixture-grant-{len(self.grants) + 1}",
                "request_id": request_id,
                "client": request["client"],
                "account": request["account"],
                "scopes": list(request["scopes"]),
                "origin_scheme": request["origin_scheme"],
                "origin_host": request["origin_host"],
            }
            self.grants.append(grant)
            self._record("oauth-approve", request_id=request_id,
                         grant_id=grant["grant_id"], client=grant["client"])
            return "ok", {key: value for key, value in request.items() if key != "nonce"}, dict(grant)

    def snapshot(self):
        with self._lock:
            active = self._active_session()
            document = {
                "schema": 1,
                "revision": len(self.audit),
                "expiry_mode": "explicit",
                "wall_clock_expiry": False,
                "active_session": None if active is None else active["session_id"],
                "accounts": self.accounts,
                "sessions": self.sessions,
                "oauth_requests": [{key: value for key, value in request.items()
                                    if key != "nonce"} for request in self.oauth_requests],
                "grants": self.grants,
                "audit": self.audit,
                "unrelated": self.unrelated,
            }
            # Round-trip so callers can never mutate server state through the copy.
            return json.loads(json.dumps(document))

    def baseline(self):
        with self._lock:
            document = {
                "schema": 1,
                "expiry_mode": "explicit",
                "wall_clock_expiry": False,
                "accounts": self.accounts,
                "unrelated": self.unrelated,
                "accounts_sha256": _state_digest(self.accounts),
                "unrelated_sha256": _state_digest(self.unrelated),
                "session_count": len(self.sessions),
                "grant_count": len(self.grants),
                "audit_count": len(self.audit),
            }
            return json.loads(json.dumps(document))


class FixtureHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, _format, *_args):
        pass

    def _send(self, status, body, content_type="text/html; charset=utf-8", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for name, value in (headers or ()):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def _redirect(self, location, cookie=None):
        self.send_response(303)
        self.send_header("Location", location)
        if cookie is not None:
            self.send_header("Set-Cookie", cookie)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _session_cookie(self):
        header = self.headers.get("Cookie", "")
        for part in header.split(";"):
            name, _, value = part.strip().partition("=")
            if name == AUTH_SESSION_COOKIE:
                return value
        return None

    def _cookie_session(self):
        return self.server.auth_state.session_for_cookie(self._session_cookie())

    def _cookie_state_name(self):
        cookie = self._session_cookie()
        if cookie is None:
            return "signed-out"
        record = self._cookie_session()
        return "unknown" if record is None else record["state"]

    def _control_authorized(self):
        supplied = self.headers.get(AUTH_CONTROL_HEADER, "")
        expected = getattr(self.server, "control_token", "")
        return bool(expected) and hmac.compare_digest(supplied, expected)

    def _origin_host(self):
        host = (self.headers.get("Host") or "").strip()
        return host.partition(":")[0].strip("[]").lower()

    def _read_websocket_bytes(self, length):
        data = bytearray()
        while len(data) < length:
            chunk = self.rfile.read(length - len(data))
            if not chunk:
                raise EOFError("WebSocket peer closed the connection")
            data.extend(chunk)
        return bytes(data)

    def _send_websocket_frame(self, opcode, payload):
        length = len(payload)
        if length <= 125:
            header = bytes((0x80 | opcode, length))
        elif length <= 0xFFFF:
            header = bytes((0x80 | opcode, 126)) + length.to_bytes(2, "big")
        else:
            header = bytes((0x80 | opcode, 127)) + length.to_bytes(8, "big")
        self.wfile.write(header + payload)
        self.wfile.flush()

    def _read_websocket_frame(self):
        first, second = self._read_websocket_bytes(2)
        opcode = first & 0x0F
        if first & 0x70 or not first & 0x80:
            raise ValueError("Fragmented or extended WebSocket frames are not supported by this fixture")
        if not second & 0x80:
            raise ValueError("Client WebSocket frames must be masked")
        length = second & 0x7F
        if length == 126:
            length = int.from_bytes(self._read_websocket_bytes(2), "big")
        elif length == 127:
            length = int.from_bytes(self._read_websocket_bytes(8), "big")
        if length > MAX_WEBSOCKET_FRAME_BYTES:
            raise ValueError("WebSocket fixture frame exceeds its small test limit")
        mask = self._read_websocket_bytes(4)
        payload = self._read_websocket_bytes(length)
        return opcode, bytes(value ^ mask[index % 4] for index, value in enumerate(payload))

    def _serve_websocket(self):
        key = self.headers.get("Sec-WebSocket-Key", "")
        try:
            origin = urlsplit(self.headers.get("Origin", ""))
            origin_port = origin.port
        except ValueError:
            origin = urlsplit("")
            origin_port = None
        expected_default_port = 443 if origin.scheme == "https" else 80
        origin_allowed = (
            origin.scheme in ("http", "https")
            and origin.hostname in LOOPBACK_HOSTS
            and origin.username is None and origin.password is None
            and (origin_port or expected_default_port) == self.server.server_address[1]
        )
        try:
            decoded_key = base64.b64decode(key, validate=True)
        except (binascii.Error, ValueError):
            decoded_key = b""
        if (self.headers.get("Upgrade", "").lower() != "websocket"
                or "upgrade" not in self.headers.get("Connection", "").lower()
                or self.headers.get("Sec-WebSocket-Version") != "13"
                or not origin_allowed
                or len(decoded_key) != 16):
            self._send(400, b"Invalid loopback WebSocket handshake", "text/plain; charset=utf-8")
            return

        accept = base64.b64encode(hashlib.sha1((key + WEBSOCKET_GUID).encode("ascii")).digest()).decode("ascii")
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.wfile.flush()
        self.close_connection = True
        self.connection.settimeout(5)
        try:
            while True:
                opcode, payload = self._read_websocket_frame()
                if opcode == 0x8:
                    self._send_websocket_frame(0x8, payload[:125])
                    return
                if opcode == 0x9:
                    self._send_websocket_frame(0xA, payload[:125])
                    continue
                if opcode != 0x1:
                    self._send_websocket_frame(0x8, b"\x03\xEB")
                    return
                self._send_websocket_frame(0x1, payload)
        except (BrokenPipeError, ConnectionResetError, EOFError, OSError, ValueError):
            return

    def _read_auth_form(self, limit=AUTH_LOGIN_BODY_LIMIT):
        try:
            length = int(self.headers.get("Content-Length", "-1"))
        except ValueError:
            return None
        if length < 0 or length > limit:
            return None
        payload = self.rfile.read(length)
        if len(payload) != length:
            return None
        return {key: values[-1] for key, values in
                parse_qs(payload.decode("utf-8", errors="replace"),
                         keep_blank_values=True).items()}

    def _send_auth_error(self, status, message):
        body = json.dumps({"error": message}, separators=(",", ":")).encode("utf-8")
        self._send(status, body, "application/json; charset=utf-8")

    def _send_basic_auth_challenge(self, realm):
        # Never record or reflect Authorization values. The only accepted
        # credentials are the published synthetic fixture pair above.
        self.send_response(401)
        self.send_header("WWW-Authenticate", f'Basic realm="{realm}", charset="UTF-8"')
        self.send_header("Content-Length", "0")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()

    def _serve_basic_auth(self, realm, always_reject=False):
        if not always_reject and self.headers.get("Authorization") == EXPECTED_AUTH:
            self._send(200, AUTH_BODY)
        else:
            self._send_basic_auth_challenge(realm)

    def _render_auth_session_page(self):
        record = self._cookie_session()
        state_name = self._cookie_state_name()
        if record is not None:
            account_label = self.server.auth_state.snapshot()["accounts"].get(
                record["account"], {}).get("display_name", record["account"])
            marker = record["session_id"]
        else:
            account_label = "Not signed in"
            marker = ""
        page = AUTH_SESSION_PAGE
        for placeholder, value in ((b"__SESSION_STATE__", state_name),
                                   (b"__ACCOUNT_LABEL__", account_label),
                                   (b"__SESSION_MARKER__", marker)):
            page = page.replace(placeholder, html.escape(value).encode("utf-8"))
        return page

    @staticmethod
    def _render_vg16_storage_page(seed):
        seed_storage = (
            f"localStorage.setItem({json.dumps(VG16_STORAGE_KEY)}, 'keep');"
            if seed else ""
        )
        body = f"""<!doctype html><meta charset="utf-8">
<title>VG-16 storage fixture</title><h1>VG-16 storage fixture</h1>
<p id="durable-cookie-state" data-state="pending">Durable cookie pending</p>
<p id="local-storage-state" data-state="pending">Local storage pending</p>
<script>
{seed_storage}
const cookiePresent = document.cookie.split(';').some(
  item => item.trim() === {json.dumps(VG16_DURABLE_COOKIE + '=' + VG16_DURABLE_COOKIE_VALUE)}
);
const storagePresent = localStorage.getItem({json.dumps(VG16_STORAGE_KEY)}) === 'keep';
const cookie = document.getElementById('durable-cookie-state');
const storage = document.getElementById('local-storage-state');
cookie.dataset.state = cookiePresent ? 'present' : 'missing';
cookie.textContent = cookiePresent ? 'Durable cookie present' : 'Durable cookie missing';
storage.dataset.state = storagePresent ? 'present' : 'missing';
storage.textContent = storagePresent ? 'Local storage present' : 'Local storage missing';
console.log('RUNE_CEF_VG16_STORAGE_CHECK ' + JSON.stringify({{
  durable_cookie: cookiePresent, local_storage: storagePresent
}}));
</script>"""
        return body.encode("utf-8")

    def _oauth_consent_page(self, request):
        request_id = html.escape(request["request_id"], quote=True)
        nonce = html.escape(request["nonce"], quote=True)
        account = html.escape(FIXTURE_DISPLAY_NAME)
        approve_url = (f"/auth-session/oauth/approve?request={request_id}&nonce={nonce}")
        body = f"""<!doctype html>
<meta charset="utf-8">
<title>Fixture OAuth consent</title>
<h1>Fixture OAuth consent</h1>
<p>Signed in as <strong id="oauth-account">{account}</strong>.</p>
<p>Client <code id="oauth-client">{html.escape(request['client'])}</code> requests scope
<code>{html.escape(', '.join(request['scopes']))}</code>.</p>
<p><a id="oauth-approve" data-action="oauth-approve" href="{approve_url}">Approve fixture connection</a></p>
<p><a id="oauth-cancel" href="/auth-session">Cancel and return</a></p>
<script>
document.getElementById('oauth-approve').addEventListener('click', event => {{
  if (!event.isTrusted) return;
  event.preventDefault();
  console.log('RUNE_CEF_AUTH_SESSION_ACTION ' + JSON.stringify({{
    action: 'oauth-approve', trusted: true, request_id: {json.dumps(request['request_id'])}
  }}));
  window.location.href = event.currentTarget.href;
}});
</script>"""
        return body.encode("utf-8")

    def _oauth_complete_page(self, request, grant):
        payload = {"type": "rune-fixture-oauth-grant", "grant_id": grant["grant_id"],
                   "client": grant["client"]}
        body = f"""<!doctype html>
<meta charset="utf-8">
<title>Fixture OAuth connection complete</title>
<h1>Fixture connection approved</h1>
<p>Grant <code id="oauth-grant">{html.escape(grant['grant_id'])}</code> for
<code>{html.escape(grant['client'])}</code> is ready for the fixture page.</p>
<p><button id="oauth-close" type="button" onclick="window.close()">Close fixture popup</button></p>
<script>
const payload = {json.dumps(payload)};
if (window.opener) window.opener.postMessage(payload, location.origin);
</script>"""
        return body.encode("utf-8")

    def do_GET(self):
        requested_url = urlsplit(self.path)
        path = requested_url.path
        if path == "/websocket" and self.headers.get("Upgrade", "").lower() == "websocket":
            self._serve_websocket()
            return
        if path.startswith("/control/"):
            if not self._control_authorized():
                self._send_auth_error(401, "fixture control token required")
            elif path == "/control/auth-session/state":
                body = json.dumps(self.server.auth_state.snapshot(),
                                  sort_keys=True, separators=(",", ":")).encode("utf-8")
                self._send(200, body, "application/json; charset=utf-8")
            elif path == "/control/auth-session/reset":
                self._send_auth_error(405, "fixture control reset requires POST")
            else:
                self._send_auth_error(404, "unknown fixture control route")
        elif path == "/auth-session":
            self._send(200, self._render_auth_session_page())
        elif path == "/profile-storage":
            self._send(200, PROFILE_STORAGE_PAGE)
        elif path == "/profile-storage/state":
            cookie_value = None
            for part in self.headers.get("Cookie", "").split(";"):
                name, _, value = part.strip().partition("=")
                if name == PROFILE_STORAGE_COOKIE:
                    cookie_value = value
                    break
            if not cookie_value or not PROFILE_STORAGE_VALUE.fullmatch(cookie_value):
                cookie_value = None
            body = json.dumps({"value": cookie_value}, separators=(",", ":")).encode("utf-8")
            self._send(200, body, "application/json; charset=utf-8")
        elif path == "/vg16/storage/seed":
            body = self._render_vg16_storage_page(seed=True)
            cookie = (f"{VG16_DURABLE_COOKIE}={VG16_DURABLE_COOKIE_VALUE}; "
                      "Max-Age=31536000; Path=/; SameSite=Lax")
            self._send(200, body, headers=[("Set-Cookie", cookie)])
        elif path == "/vg16/storage/check":
            self._send(200, self._render_vg16_storage_page(seed=False))
        elif path == "/auth-session/oauth/start":
            query = parse_qs(requested_url.query)
            client = query.get("client", [""])[-1]
            host = self._origin_host()
            if host not in LOOPBACK_HOSTS:
                self._send_auth_error(400, "OAuth fixture start requires a loopback origin")
            else:
                outcome, request = self.server.auth_state.oauth_start(
                    client, self._session_cookie(), host)
                if outcome == "unknown-client":
                    self._send_auth_error(400, "Unknown fixture OAuth client")
                elif outcome == "no-active-session":
                    self._send(409, b"<!doctype html><meta charset=utf-8>"
                                    b"<title>Fixture OAuth sign-in required</title>"
                                    b"<h1>Sign in to the fixture account before approving the fixture connection.</h1>")
                elif outcome == "request-pending":
                    self._send_auth_error(409, "A fixture OAuth request is already pending")
                else:
                    self._send(200, self._oauth_consent_page(request))
        elif path == "/auth-session/oauth/approve":
            query = parse_qs(requested_url.query)
            request_id = query.get("request", [""])[-1]
            nonce = query.get("nonce", [""])[-1]
            outcome, request, grant = self.server.auth_state.oauth_approve(
                request_id, nonce, self._session_cookie())
            if outcome == "ok":
                self._redirect(f"/auth-session/oauth/complete?request={grant['request_id']}"
                               f"&grant={grant['grant_id']}")
            elif outcome == "no-active-session":
                self._send_auth_error(409, "Fixture OAuth approval requires an active fixture session")
            elif outcome == "unknown-request":
                self._send_auth_error(404, "Unknown fixture OAuth request")
            elif outcome == "request-not-pending":
                self._send_auth_error(409, "Fixture OAuth request is not pending")
            elif outcome == "invalid-nonce":
                self._send_auth_error(403, "Invalid fixture OAuth consent nonce")
            else:
                self._send_auth_error(403, "Fixture OAuth request account mismatch")
        elif path == "/auth-session/oauth/complete":
            query = parse_qs(requested_url.query)
            request_id = query.get("request", [""])[-1]
            grants = [grant for grant in self.server.auth_state.snapshot()["grants"]
                      if grant["request_id"] == request_id]
            if grants:
                self._send(200, self._oauth_complete_page({"request_id": request_id}, grants[-1]))
            else:
                self._send_auth_error(404, "Unknown fixture OAuth grant")
        elif path in ("/", "/page/a", "/page/b"):
            self._send(200, NAVIGATION_PAGE)
        elif path == "/tls":
            self._send(200, b'<!doctype html><meta charset="utf-8"><title>Self-signed TLS fixture</title><h1 id="tls-fixture">Self-signed TLS fixture</h1>')
        elif path == "/websocket":
            self._send(200, WEBSOCKET_PAGE)
        elif path == "/web-platform":
            self._send(200, WEB_PLATFORM_PAGE)
        elif path == "/worker-fixture.js":
            self._send(200, WORKER_FIXTURE, "application/javascript; charset=utf-8",
                       headers=[("X-Content-Type-Options", "nosniff")])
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
        elif path == "/download-lifecycle":
            self._send(200, DOWNLOAD_LIFECYCLE_PAGE)
        elif path == "/download/slow":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="fixture-cancel.bin"')
            self.send_header("Content-Length", str(DOWNLOAD_LIFECYCLE_BYTES))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                offset = 0
                while offset < DOWNLOAD_LIFECYCLE_BYTES:
                    amount = min(DOWNLOAD_LIFECYCLE_CHUNK_BYTES, DOWNLOAD_LIFECYCLE_BYTES - offset)
                    start = offset % len(DOWNLOAD_PATTERN)
                    pattern = DOWNLOAD_PATTERN[start:] + DOWNLOAD_PATTERN[:start]
                    repeats = (amount + len(pattern) - 1) // len(pattern)
                    self.wfile.write((pattern * repeats)[:amount])
                    offset += amount
                    if offset < DOWNLOAD_LIFECYCLE_BYTES:
                        time.sleep(DOWNLOAD_LIFECYCLE_DELAY_SECONDS)
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif path == "/download/interrupted":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="fixture-interrupted.bin"')
            self.send_header("Content-Length", str(DOWNLOAD_INTERRUPTED_ADVERTISED_BYTES))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                prefix = DOWNLOAD_PATTERN * (DOWNLOAD_INTERRUPTED_PREFIX_BYTES // len(DOWNLOAD_PATTERN))
                self.wfile.write(prefix)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                # HTTP/1.0 closes this response after the deliberately short body.
                self.close_connection = True
        elif path == "/download/redirect":
            self.send_response(302)
            self.send_header("Location", "/download")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif path == "/download/unicode":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition",
                             "attachment; filename=download.txt; filename*=UTF-8''caf%C3%A9-%E6%97%A5%E6%9C%AC.txt")
            self.send_header("Content-Length", str(len(DOWNLOAD_BODY)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(DOWNLOAD_BODY)
        elif path in ("/download/unknown", "/download/large"):
            body_size = DOWNLOAD_UNKNOWN_BYTES if path.endswith("unknown") else DOWNLOAD_LARGE_BYTES
            filename = "fixture-unknown.bin" if path.endswith("unknown") else "fixture-large.bin"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
            self.send_header("Cache-Control", "no-store")
            if path.endswith("large"):
                self.send_header("Content-Length", str(body_size))
            self.end_headers()
            try:
                remaining = body_size
                while remaining:
                    amount = min(remaining, DOWNLOAD_STREAM_CHUNK_BYTES)
                    offset = body_size - remaining
                    start = offset % len(DOWNLOAD_PATTERN)
                    chunk = DOWNLOAD_PATTERN[start:] + DOWNLOAD_PATTERN[:start]
                    if amount > len(chunk):
                        chunk = (chunk * ((amount + len(chunk) - 1) // len(chunk)))[:amount]
                    self.wfile.write(chunk[:amount])
                    remaining -= amount
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                if path.endswith("unknown"):
                    self.close_connection = True
        elif path == "/auth":
            self._serve_basic_auth("Local fixture")
        elif path == "/auth-reject":
            self._serve_basic_auth(AUTH_REJECT_REALM, always_reject=True)
        elif path == "/auth-delayed":
            if self.headers.get("Authorization") == EXPECTED_AUTH:
                self._send(200, AUTH_BODY)
            else:
                # A fixed delay lets the native harness issue this request in a
                # background tab and observe the later challenge deterministically.
                time.sleep(AUTH_DELAY_SECONDS)
                self._send_basic_auth_challenge(AUTH_DELAYED_REALM)
        elif path == "/upload":
            self._send(200, b'<!doctype html><meta charset="utf-8"><title>Upload fixture</title><h1>Upload fixture</h1><form action="/upload" method="post" enctype="multipart/form-data"><label for="upload-file">Choose a disposable local file</label><input id="upload-file" name="file" type="file"><button type="submit">Send file</button></form>')
        elif path == "/beforeunload":
            self._send(200, BEFOREUNLOAD_PAGE)
        elif path == "/permissions":
            page = PERMISSIONS_PAGE
            if "loading=1" in requested_url.query.split("&"):
                page = page.replace(b"</main>",
                    b'<img id="permission-pending-load" alt="Pending local resource" src="/slow-resource"></main>')
            self._send(200, page)
        elif path == "/media-permissions":
            page = MEDIA_PERMISSIONS_PAGE
            if "loading=1" in requested_url.query.split("&"):
                page = page.replace(b"</main>",
                    b'<img id="media-permission-pending-load" alt="Pending local resource" src="/slow-resource"></main>')
            self._send(200, page)
        elif path == "/media-frames":
            port = self.server.server_address[1]
            page = MEDIA_FRAMES_PAGE.replace("__FIXTURE_PORT__", str(port)).encode("utf-8")
            self._send(200, page)
        elif path == "/downloads":
            self._send(200, DOWNLOADS_PAGE)
        elif path == "/pdf-journey":
            self._send(200, PDF_JOURNEY_PAGE)
        elif path in ("/pdf-fixture.pdf", "/pdf-fixture-download"):
            self.send_response(200)
            self.send_header("Content-Type", "application/pdf")
            disposition = "attachment" if path.endswith("-download") else "inline"
            self.send_header("Content-Disposition", f'{disposition}; filename="fixture-journey.pdf"')
            self.send_header("Content-Length", str(len(PDF_FIXTURE_BODY)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(PDF_FIXTURE_BODY)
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
        path = urlsplit(self.path).path
        if path == "/control/auth-session/reset":
            if not self._control_authorized():
                self._send_auth_error(401, "fixture control token required")
                return
            self.server.auth_state.reset()
            body = json.dumps(self.server.auth_state.snapshot(),
                              sort_keys=True, separators=(",", ":")).encode("utf-8")
            self._send(200, body, "application/json; charset=utf-8")
            return
        if path == "/profile-storage/state":
            try:
                length = int(self.headers.get("Content-Length", "-1"))
            except ValueError:
                length = -1
            if length < 0:
                self._send(411, b'{"error":"Content-Length required"}', "application/json; charset=utf-8")
                return
            if length > PROFILE_STORAGE_BODY_LIMIT:
                self._send(413, b'{"error":"Profile storage request is too large"}',
                           "application/json; charset=utf-8")
                self.close_connection = True
                return
            raw = self.rfile.read(length)
            if len(raw) != length:
                self._send(400, b'{"error":"Incomplete profile storage request"}',
                           "application/json; charset=utf-8")
                return
            try:
                payload = json.loads(raw)
            except (UnicodeDecodeError, json.JSONDecodeError):
                payload = None
            if (not isinstance(payload, dict) or set(payload) != {"value"}
                    or (payload["value"] is not None
                        and (not isinstance(payload["value"], str)
                             or PROFILE_STORAGE_VALUE.fullmatch(payload["value"]) is None))):
                self._send(400, b'{"error":"Profile value must be 1 to 64 letters, numbers, underscores, or hyphens, or null to clear"}',
                           "application/json; charset=utf-8")
                return
            if payload["value"] is None:
                cookie = f"{PROFILE_STORAGE_COOKIE}=; Max-Age=0; Path=/; HttpOnly; SameSite=Lax"
            else:
                cookie = (f"{PROFILE_STORAGE_COOKIE}={payload['value']}; Max-Age=86400; "
                          "Path=/; HttpOnly; SameSite=Lax")
            body = b'{"saved":true}'
            self._send(200, body, "application/json; charset=utf-8", headers=[("Set-Cookie", cookie)])
            return
        if path == "/auth-session/login":
            form = self._read_auth_form()
            if form is None:
                self._send_auth_error(413, "Fixture login form is missing or too large")
                return
            outcome, record = self.server.auth_state.login(
                form.get("username", ""), form.get("password", ""))
            if outcome == "ok":
                cookie = f"{AUTH_SESSION_COOKIE}={record['cookie_value']}; " \
                         f"{AUTH_SESSION_COOKIE_ATTRIBUTES}"
                self._redirect("/auth-session", cookie)
            elif outcome == "already-authenticated":
                self._send_auth_error(409, "A fixture session is already active")
            else:
                self._send_auth_error(403, "Invalid disposable fixture credentials")
            return
        if path == "/auth-session/logout":
            if self._read_auth_form() is None:
                self._send_auth_error(413, "Fixture logout form is missing or too large")
                return
            outcome, _ = self.server.auth_state.logout(self._session_cookie())
            if outcome == "ok":
                cookie = f"{AUTH_SESSION_COOKIE}=; Max-Age=0; {AUTH_SESSION_COOKIE_ATTRIBUTES}"
                self._redirect("/auth-session", cookie)
            else:
                self._send_auth_error(409, "No active fixture session to clear")
            return
        if path == "/auth-session/expire":
            if self._read_auth_form() is None:
                self._send_auth_error(413, "Fixture expiry form is missing or too large")
                return
            outcome, _ = self.server.auth_state.expire(self._session_cookie())
            if outcome == "ok":
                self._redirect("/auth-session")
            else:
                self._send_auth_error(409, "No active fixture session to expire")
            return
        if path != "/upload":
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
    control_token = "fixture-control-token"

    def __init__(self, *args, control_token=None, **kwargs):
        super().__init__(*args, **kwargs)
        if control_token is not None:
            self.control_token = control_token
        self.auth_state = AuthSessionState()


def enable_fixture_tls(server, cert_path=None, key_path=None):
    """Wrap a loopback fixture server with an on-demand, untrusted test cert."""
    if cert_path is None and key_path is None:
        cert_path, key_path = ensure_fixture_tls(TLS_CACHE_DIR)
    else:
        cert_path = TLS_CERT_PATH if cert_path is None else cert_path
        key_path = TLS_KEY_PATH if key_path is None else key_path
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certfile=cert_path, keyfile=key_path)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=18796, help="loopback port (default: 18796; use 0 for an ephemeral port)")
    parser.add_argument("--https-port", type=int,
                        help="optional loopback HTTPS port for the deliberately self-signed TLS fixture")
    parser.add_argument("--control-token",
                        help="out-of-band token for /control/auth-session/* (default: random, printed to stderr)")
    args = parser.parse_args()
    control_token = args.control_token or secrets.token_hex(16)
    with FixtureServer(("127.0.0.1", args.port), FixtureHandler,
                       control_token=control_token) as server:
        tls_server = None
        tls_thread = None
        host, port = server.server_address
        print(f"Rune navigation fixture listening at http://{host}:{port}", flush=True)
        if args.https_port is not None:
            tls_server = enable_fixture_tls(FixtureServer(
                ("127.0.0.1", args.https_port), FixtureHandler,
                control_token=control_token
            ))
            tls_server.auth_state = server.auth_state
            tls_thread = threading.Thread(target=tls_server.serve_forever, daemon=True)
            tls_thread.start()
            tls_host, tls_port = tls_server.server_address
            print(f"Rune self-signed TLS fixture listening at https://{tls_host}:{tls_port}", flush=True)
        # The control token stays on stderr so it never enters the captured stdout
        # run log that the browser page or a log reader can see.
        print(f"{AUTH_CONTROL_TOKEN_MARKER} token={control_token}", file=sys.stderr, flush=True)
        baseline = json.dumps(server.auth_state.baseline(), sort_keys=True, separators=(",", ":"))
        print(f"{AUTH_BASELINE_MARKER} {baseline}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            if tls_server is not None:
                tls_server.shutdown()
                tls_server.server_close()
                tls_thread.join(timeout=2)


if __name__ == "__main__":
    main()
