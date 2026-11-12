#!/usr/bin/env python3
"""Synthetic tests for build provenance capture and validation."""

import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SOURCE = Path(__file__).with_name("capture_provenance.py")


class ProvenanceFixture:
    def __init__(self, directory: Path):
        self.repo = directory / "repo"
        self.root = self.repo / "spike/rune-cef"
        self.script = self.root / "capture_provenance.py"
        self.app = self.root / ".cache/CrabRuneProbe.app"
        self.executable = self.app / "Contents/MacOS/CrabRuneProbe"
        self.build_executable = self.root / "target/debug/crab-rune-bootstrap-spike"
        self.library = self.root / "cef-host/.build/debug/libCrabRuneCEF.dylib"
        self.manifest = self.root / ".cache/build-provenance.json"

        self.root.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SOURCE, self.script)
        required = [
            "src/main.rs", "build.rs", "Cargo.toml", "Cargo.lock", "run.sh",
            "patches/cef-auth-io-thread.patch",
            "cef-host/Package.swift", "fixture.html", "navigation-fixture.html",
            "beforeunload-fixture.html", "fixture_server.py", "verify.py",
            "verify-navigation.py", "verify-close.py", "verify-auth.py", "verify-tabs.py", "verify-windows.py", "capabilities-fixture.html",
        ]
        for item in required:
            path = self.root / item
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"fixture:{item}\n", encoding="utf-8")
        vendor = self.repo / "Vendor/CefSwift"
        (vendor / "Sources/CrabRuneCEF").mkdir(parents=True, exist_ok=True)
        (vendor / "Package.swift").write_text("// vendor package\n", encoding="utf-8")
        (vendor / "CEF_VERSION.json").write_text("{}\n", encoding="utf-8")
        (vendor / "Sources/CrabRuneCEF/Host.swift").write_text("// native input\n", encoding="utf-8")
        native = self.root / "cef-host/Sources/NativeAXBridge"
        (native / "include").mkdir(parents=True, exist_ok=True)
        (native / "NativeWindowLifecycle.m").write_text("// lifecycle\n", encoding="utf-8")
        (native / "include/NativeAXBridge.h").write_text("// declarations\n", encoding="utf-8")

        self.executable.parent.mkdir(parents=True, exist_ok=True)
        self.executable.write_bytes(b"signed-app-binary-v1")
        self.build_executable.parent.mkdir(parents=True, exist_ok=True)
        self.build_executable.write_bytes(b"compiled-build-binary-v1")
        self.library.parent.mkdir(parents=True, exist_ok=True)
        self.library.write_bytes(b"native-library-v1")
        self.module = self._load_module()
        self.capture()

    def _load_module(self):
        spec = importlib.util.spec_from_file_location("synthetic_capture_provenance", self.script)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def arguments(self, repackage=False):
        args = [
            sys.executable, str(self.script), "--app", str(self.app),
            "--library", str(self.library), "--output", str(self.manifest),
        ]
        if repackage:
            args.append("--repackage")
        return args

    def capture(self, repackage=False, success=True):
        result = subprocess.run(self.arguments(repackage), capture_output=True, text=True)
        if success:
            if result.returncode:
                raise AssertionError(result.stderr)
        else:
            if result.returncode == 0:
                raise AssertionError("Expected provenance operation to reject changed input")
        return result

    def load_manifest(self):
        return json.loads(self.manifest.read_text(encoding="utf-8"))

    def session(self, manifest=None):
        data = self.load_manifest() if manifest is None else manifest
        return "RUNE_CEF_RUNTIME_READY cdp=off profile=incognito\nRUNE_CEF_PROVENANCE " + json.dumps(data)


class CaptureProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="rune-provenance-test-")
        self.fixture = ProvenanceFixture(Path(self.temporary.name))

    def tearDown(self):
        self.temporary.cleanup()

    def test_matching_manifest_and_session_pass(self):
        manifest = self.fixture.load_manifest()
        validated = self.fixture.module.session_provenance(self.fixture.root, self.fixture.session())
        self.assertEqual(manifest, validated)
        self.assertIn("NativeWindowLifecycle.m", "\n".join(manifest["source_files"]))
        self.assertIn("NativeAXBridge.h", "\n".join(manifest["source_files"]))

    def test_missing_duplicate_and_stale_startup_records_fail(self):
        fixture = self.fixture
        with self.assertRaises(AssertionError):
            fixture.module.session_provenance(fixture.root, "RUNE_CEF_RUNTIME_READY cdp=off profile=incognito")
        valid = fixture.session()
        with self.assertRaises(AssertionError):
            fixture.module.session_provenance(fixture.root, valid + "\n" + valid.splitlines()[-1])
        stale = fixture.load_manifest()
        stale["binary_sha256"] = "0" * 64
        with self.assertRaises(AssertionError):
            fixture.module.session_provenance(fixture.root, fixture.session(stale))

    def test_source_native_app_and_build_changes_fail_validation(self):
        fixture = self.fixture
        edits = [
            fixture.root / "src/main.rs",
            fixture.library,
            fixture.executable,
            fixture.build_executable,
        ]
        for path in edits:
            with self.subTest(path=path):
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                try:
                    with self.assertRaises(AssertionError):
                        fixture.module.session_provenance(fixture.root, fixture.session())
                finally:
                    path.write_bytes(original)

    def test_repackage_refreshes_signed_app_hash_only(self):
        fixture = self.fixture
        before = fixture.load_manifest()
        fixture.executable.write_bytes(b"signed-app-binary-v2-bridge-setting")
        fixture.capture(repackage=True)
        after = fixture.load_manifest()
        self.assertNotEqual(before["binary_sha256"], after["binary_sha256"])
        for key in (
            "schema", "source_sha256", "source_files", "build_binary_sha256",
            "native_library_sha256", "native_library_path",
        ):
            self.assertEqual(before[key], after[key], key)
        self.assertEqual(after["binary_sha256"], fixture.module.sha256(fixture.executable))
        self.assertEqual(after, fixture.module.session_provenance(fixture.root, fixture.session(after)))

    def test_repackage_refuses_source_or_native_changes(self):
        fixture = self.fixture
        for path in (fixture.root / "src/main.rs", fixture.library):
            with self.subTest(path=path):
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                try:
                    fixture.capture(repackage=True, success=False)
                finally:
                    path.write_bytes(original)


if __name__ == "__main__":
    unittest.main(verbosity=2)
