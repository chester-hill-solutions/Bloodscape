"""Focused package-boundary checks; no CEF download, build, or codesign."""

import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("package-rust-app.py")
SPEC = importlib.util.spec_from_file_location("package_rust_app", SCRIPT)
package = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class PackageBoundaryTests(unittest.TestCase):
    def create_build(self, root):
        (root / "src").mkdir()
        source = root / "src/app.rs"
        source.write_text("fn main() {}\n", encoding="utf-8")
        binaries = {}
        for name in ("crabscape", "crab-cef-helper"):
            binary = root / "target" / name
            binary.parent.mkdir(exist_ok=True)
            binary.write_bytes(("binary:" + name).encode())
            binaries[name] = {"path": str(binary), "sha256": digest(binary)}

        framework = root / "sdk" / "Chromium Embedded Framework.framework"
        framework.mkdir(parents=True)
        cef_binary = framework / "Chromium Embedded Framework"
        cef_binary.write_bytes(b"pinned-cef")
        cef_hash = digest(cef_binary)
        compile_path = root / "compile.json"
        compile_data = {
            "source_sha256": {"src/app.rs": digest(source)},
            "binaries": {name: record["sha256"] for name, record in binaries.items()},
        }
        compile_path.write_text(json.dumps(compile_data), encoding="utf-8")
        build_path = root / "build.json"
        build_data = {
            "source_sha256": compile_data["source_sha256"],
            "binaries": binaries,
            "compile_receipt": {"path": str(compile_path), "sha256": digest(compile_path)},
            "cef_sdk": {"framework": str(framework), "framework_sha256": cef_hash},
        }
        build_path.write_text(json.dumps(build_data), encoding="utf-8")
        return build_path, compile_path, source, binaries, cef_binary, cef_hash

    def test_package_options_expose_log_file_and_plist_environment(self):
        args = package.build_parser(False).parse_args([
            "--build-receipt", "build.json", "--output", "CrabScape.app",
            "--log-file", "runtime.log",
        ])
        self.assertEqual(args.log_file, Path("runtime.log"))
        with tempfile.TemporaryDirectory() as temp:
            plist = Path(temp) / "Info.plist"
            package.write_plist(plist, "CrabScape", "crabscape", "test.bundle",
                                environment={"CRAB_RUST_LOG": "/tmp/runtime.log"})
            values = plistlib.loads(plist.read_bytes())
            self.assertEqual(values["LSEnvironment"]["CRAB_RUST_LOG"], "/tmp/runtime.log")

    def test_plists_declare_privacy_usage_descriptions(self):
        with tempfile.TemporaryDirectory() as temp:
            for helper in (False, True):
                plist = Path(temp) / ("helper.plist" if helper else "app.plist")
                package.write_plist(plist, "CrabScape", "crabscape", "test.bundle",
                                    helper=helper)
                values = plistlib.loads(plist.read_bytes())
                for key in ("NSCameraUsageDescription", "NSMicrophoneUsageDescription",
                            "NSLocationUsageDescription",
                            "NSBluetoothAlwaysUsageDescription"):
                    self.assertIsInstance(values.get(key), str, key)

    def test_build_verification_binds_sources_compiler_receipt_binaries_and_cef(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build_path, _, _, _, _, cef_hash = self.create_build(root)
            verified = package.verify_product_build(
                build_path, root=root, pinned_framework_sha256=cef_hash
            )
            self.assertEqual(verified["framework"].name,
                             "Chromium Embedded Framework.framework")

    def test_source_drift_after_build_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build_path, _, source, _, _, cef_hash = self.create_build(root)
            source.write_text("fn main() { /* changed */ }\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "source src/app.rs"):
                package.verify_product_build(
                    build_path, root=root, pinned_framework_sha256=cef_hash
                )

    def test_compiler_receipt_drift_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build_path, compile_path, _, _, _, cef_hash = self.create_build(root)
            compile_path.write_text("{}\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "compiler receipt"):
                package.verify_product_build(
                    build_path, root=root, pinned_framework_sha256=cef_hash
                )

    def test_built_binary_drift_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build_path, _, _, binaries, _, cef_hash = self.create_build(root)
            Path(binaries["crabscape"]["path"]).write_bytes(b"modified")
            with self.assertRaisesRegex(ValueError, "built binary crabscape"):
                package.verify_product_build(
                    build_path, root=root, pinned_framework_sha256=cef_hash
                )

    def test_framework_drift_and_wrong_pin_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build_path, _, _, _, framework_binary, cef_hash = self.create_build(root)
            with self.assertRaisesRegex(ValueError, "pinned framework"):
                package.verify_product_build(
                    build_path, root=root, pinned_framework_sha256="0" * 64
                )
            framework_binary.write_bytes(b"modified CEF")
            with self.assertRaisesRegex(ValueError, "pinned CEF framework"):
                package.verify_product_build(
                    build_path, root=root, pinned_framework_sha256=cef_hash
                )


if __name__ == "__main__":
    unittest.main()
