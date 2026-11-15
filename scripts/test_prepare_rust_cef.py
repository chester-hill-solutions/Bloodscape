import importlib.util
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("prepare_cef", Path(__file__).with_name("prepare-rust-cef.py"))
cef = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cef)


class PreparationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)

    def fixture(self):
        sdk = self.root / cef.SDK_NAME
        (sdk / "include").mkdir(parents=True)
        (sdk / "include/cef_version.h").write_text(f'#define CEF_VERSION "{cef.VERSION}"\n')
        (sdk / "include/cef_api_versions.h").write_text(
            '#elif defined(OS_MAC)\n#define CEF_API_HASH_14800 "' + cef.API_HASH + '"\n')
        framework = sdk / "Release/Chromium Embedded Framework.framework"
        framework.mkdir(parents=True)
        binary = framework / "Chromium Embedded Framework"
        binary.write_bytes(b"fixture unsigned CEF binary")
        archive = self.root / "fixture.tar.bz2"
        with tarfile.open(archive, "w:bz2") as stream:
            stream.add(sdk, arcname=cef.SDK_NAME)
        return sdk, archive, cef.sha256(binary)

    def test_extracts_only_verified_archive_and_reuses_verified_sdk(self):
        _, archive, binary_hash = self.fixture()
        with patch.object(cef, "ARCHIVE_SHA256", cef.sha256(archive)), patch.object(cef, "FRAMEWORK_SHA256", binary_hash):
            result = cef.prepare(self.root / "cache", archive)
            self.assertTrue(Path(result["framework"]).is_dir())
            archive.unlink()
            self.assertEqual(result, cef.prepare(self.root / "cache"))

    def test_wrong_archive_hash_never_extracts(self):
        _, archive, _ = self.fixture()
        cache = self.root / "cache"
        with self.assertRaisesRegex(ValueError, "archive differs"):
            cef.prepare(cache, archive)
        self.assertFalse((cache / cef.SDK_NAME).exists())

    def test_wrong_framework_never_becomes_cached_sdk(self):
        _, archive, _ = self.fixture()
        cache = self.root / "cache"
        with patch.object(cef, "ARCHIVE_SHA256", cef.sha256(archive)):
            with self.assertRaisesRegex(ValueError, "framework differs"):
                cef.prepare(cache, archive)
        self.assertEqual(list(cache.iterdir()), [])

    def test_rejects_tampered_cached_sdk_without_replacing_it(self):
        sdk, _, binary_hash = self.fixture()
        with patch.object(cef, "FRAMEWORK_SHA256", binary_hash):
            cef.verify_sdk(sdk)
            binary = sdk / "Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
            binary.write_bytes(b"tampered")
            with self.assertRaisesRegex(ValueError, "framework differs"):
                cef.verify_sdk(sdk)
            self.assertEqual(binary.read_bytes(), b"tampered")

    def test_rejects_wrong_version_and_api_headers(self):
        sdk, _, _ = self.fixture()
        header = sdk / "include/cef_version.h"
        original = header.read_text()
        header.write_text('#define CEF_VERSION "other"\n')
        with self.assertRaisesRegex(ValueError, "version header"):
            cef.verify_sdk(sdk)
        header.write_text(original)
        (sdk / "include/cef_api_versions.h").write_text("invalid")
        with self.assertRaisesRegex(ValueError, "API 14800"):
            cef.verify_sdk(sdk)

    def test_download_failure_leaves_no_reusable_archive(self):
        cache = self.root / "cache"
        def invalid_download(command, **kwargs):
            Path(command[command.index("--output") + 1]).write_bytes(b"incorrect archive")
        with patch.object(cef.subprocess, "run", side_effect=invalid_download):
            with self.assertRaisesRegex(ValueError, "archive differs"):
                cef.prepare(cache)
        self.assertEqual(list(cache.iterdir()), [])

    def test_refuses_traversal_links_special_files_and_link_descendants(self):
        for kind in ("path", "symlink", "device", "link-parent"):
            with self.subTest(kind=kind):
                archive = self.root / (kind + ".tar")
                with tarfile.open(archive, "w") as stream:
                    entry = tarfile.TarInfo("../escape" if kind == "path" else "sdk/link")
                    if kind in ("symlink", "link-parent"):
                        entry.type = tarfile.SYMTYPE
                        entry.linkname = "../../escape" if kind == "symlink" else "."
                    if kind == "device":
                        entry.type = tarfile.CHRTYPE
                    stream.addfile(entry)
                    if kind == "link-parent":
                        stream.addfile(tarfile.TarInfo("sdk/link/file"))
                with tarfile.open(archive) as stream:
                    with self.assertRaises(ValueError):
                        cef.safe_members(stream)


if __name__ == "__main__":
    unittest.main()
