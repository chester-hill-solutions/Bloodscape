import http.client
import hashlib
import json
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import fixture_server
from fixture_server import FixtureHandler, FixtureServer, MAX_UPLOAD_BYTES


class FixtureServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = FixtureServer(("127.0.0.1", 0), FixtureHandler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.port = cls.server.server_address[1]
        cls.base = f"http://127.0.0.1:{cls.port}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=2)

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
        self.assertIn("window.open('/page/b'", page)

    def test_download_is_static_attachment(self):
        with urlopen(self.base + "/download", timeout=2) as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get("Content-Disposition"), 'attachment; filename="fixture-download.txt"')
            self.assertEqual(response.read(), b"Disposable local download fixture. No real data.\n")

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


if __name__ == "__main__":
    unittest.main()
