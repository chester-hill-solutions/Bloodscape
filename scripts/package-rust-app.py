#!/usr/bin/env python3
"""Package the Rust CrabScape browser or the legacy Rune compatibility slice."""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_plist(path, bundle_name, executable, identifier, *, helper=False,
                environment=None, display_name=None):
    values = {
        "CFBundleName": bundle_name,
        "CFBundleDisplayName": display_name or bundle_name,
        "CFBundleExecutable": executable,
        "CFBundleIdentifier": identifier,
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "0.1",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSSupportsAutomaticGraphicsSwitching": True,
        "NSCameraUsageDescription": "Websites you approve can request video capture.",
        "NSMicrophoneUsageDescription": "Websites you approve can request audio capture.",
        "NSLocationUsageDescription": "Websites you approve can request your location.",
        "NSBluetoothAlwaysUsageDescription": "Websites you approve can request Bluetooth devices.",
    }
    if helper:
        values["LSUIElement"] = True
    if environment:
        values["LSEnvironment"] = environment
    with Path(path).open("wb") as stream:
        plistlib.dump(values, stream)


def inputs_manifest():
    suffixes = {".rs", ".toml", ".lock", ".h", ".py", ".json", ".html"}
    paths = [path for path in (ROOT / "rust").rglob("*")
             if path.is_file() and path.suffix in suffixes]
    paths += [ROOT / "scripts" / name for name in
              ("build-rust-app.py", "package-rust-app.py", "prepare-rust-cef.py",
               "test_package_rust_app.py", "test_prepare_rust_cef.py")]
    return {
        path.relative_to(ROOT).as_posix(): sha256(path)
        for path in sorted(set(paths))
        if not ({"target", ".cache", "__pycache__"} & set(path.parts))
    }


def check_linkage(path, role):
    linkage = subprocess.check_output(["otool", "-L", str(path)], text=True)
    if "libswift" in linkage.lower() or "libCrabRuneCEF" in linkage:
        raise ValueError(f"{role} still links the Swift runtime or legacy CEF host")
    return linkage


def verify_source_manifest(root, manifest):
    for relative, expected in manifest.items():
        path = Path(root) / relative
        require_hash(path, expected, f"source {relative}")


def verify_framework(sdk, expected_sha256):
    sdk = dict(sdk)
    framework = Path(sdk["framework"]).resolve(strict=True)
    binary = framework / "Chromium Embedded Framework"
    if framework.name != "Chromium Embedded Framework.framework":
        raise ValueError("CEF framework directory has an unexpected name")
    if sdk.get("framework_sha256") != expected_sha256:
        raise ValueError("SDK receipt does not match the pinned framework SHA-256")
    require_hash(binary, expected_sha256, "pinned CEF framework binary")
    sdk["framework"] = str(framework)
    return framework, sdk


def verify_product_build(build_path, root=ROOT, pinned_framework_sha256=None):
    build_path = Path(build_path).resolve(strict=True)
    build = json.loads(build_path.read_text(encoding="utf-8"))
    compile_receipt = build["compile_receipt"]
    compile_path = Path(compile_receipt["path"]).resolve(strict=True)
    require_hash(compile_path, compile_receipt["sha256"], "compiler receipt")
    compile_data = json.loads(compile_path.read_text(encoding="utf-8"))
    source_hashes = compile_data.get("source_sha256", {})
    if not source_hashes or source_hashes != build.get("source_sha256"):
        raise ValueError("Build and compile source manifests disagree")
    verify_source_manifest(root, source_hashes)

    binaries = build["binaries"]
    for name in ("crabscape", "crab-cef-helper"):
        info = binaries[name]
        if compile_data.get("binaries", {}).get(name) != info["sha256"]:
            raise ValueError(f"Build and compile binary hashes disagree: {name}")
        require_hash(Path(info["path"]), info["sha256"], f"built binary {name}")

    sdk = build["cef_sdk"]
    if pinned_framework_sha256 is None:
        pinned_framework_sha256 = load_pinned_framework_hash(root)
    framework, sdk = verify_framework(sdk, pinned_framework_sha256)
    return {
        "build_path": build_path,
        "build": build,
        "compile_path": compile_path,
        "compile_data": compile_data,
        "browser": Path(binaries["crabscape"]["path"]).resolve(strict=True),
        "helper": Path(binaries["crab-cef-helper"]["path"]).resolve(strict=True),
        "framework": framework,
        "cef_sdk": sdk,
    }


def load_pinned_framework_hash(root=ROOT):
    script = Path(root) / "scripts/prepare-rust-cef.py"
    spec = importlib.util.spec_from_file_location("crab_prepare_rust_cef", script)
    if spec is None or spec.loader is None:
        raise ValueError("Could not load the CEF SDK pin")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.FRAMEWORK_SHA256


def require_hash(path, expected, label):
    path = Path(path)
    if not path.is_file() or sha256(path) != expected:
        raise ValueError(f"{label} differs from the build receipt: {path}")


def build_parser(legacy):
    parser = argparse.ArgumentParser(description=__doc__)
    if legacy:
        parser.add_argument("--browser", type=Path, required=True)
        parser.add_argument("--helper", type=Path, required=True)
        parser.add_argument("--framework", type=Path, required=True)
        parser.add_argument("--compile-receipt", type=Path)
        parser.add_argument(
            "--fixture",
            type=Path,
            help="loopback fixture page the legacy slice opens (or pass --start-url)",
        )
        parser.add_argument("--reuse-framework-signature", action="store_true")
        parser.add_argument("--framework-source-receipt", type=Path)
        parser.add_argument("--disposable", action="store_true", default=True)
    else:
        parser.add_argument("--build-receipt", type=Path, required=True)
        parser.add_argument("--start-url", "--url", dest="start_url")
        parser.add_argument("--support-dir", type=Path)
        parser.add_argument("--log-file", type=Path,
                            help="redirect native startup and shutdown logs to this file")
        parser.add_argument("--disposable", action="store_true",
                            help="select the mock keychain for disposable data")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--display-name")
    parser.add_argument("--bundle-id")
    parser.add_argument("--agent-read", action="store_true")
    parser.add_argument("--agent-journey", action="store_true")
    parser.add_argument("--profiles", action="store_true")
    parser.add_argument("--private-profiles", action="store_true")
    parser.add_argument("--fake-media", action="store_true")
    if legacy:
        parser.add_argument("--start-url", "--url", dest="start_url")
    return parser


def main(legacy=False):
    parser = build_parser(legacy)
    args = parser.parse_args()
    package_sources_before = inputs_manifest()
    if args.agent_read and args.agent_journey:
        parser.error("read-only and journey agent modes cannot be enabled together")
    args.profiles = args.profiles or args.private_profiles

    build = None
    if legacy:
        browser, helper, framework = (
            path.resolve(strict=True) for path in (args.browser, args.helper, args.framework)
        )
        compile_path = args.compile_receipt.resolve(strict=True) if args.compile_receipt else None
        executable_name = "CrabRustBrowser"
        bundle_name = "CrabRustBrowser"
        start_url = args.start_url
        if start_url:
            try:
                parsed = urlsplit(start_url)
                port = parsed.port
            except ValueError:
                parser.error("--start-url must be a valid loopback HTTP(S) URL")
            if (parsed.scheme not in {"http", "https"}
                    or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}
                    or parsed.username is not None or parsed.password is not None
                    or port == 0):
                parser.error("--start-url must be a loopback HTTP(S) fixture without credentials")
        elif args.fixture:
            start_url = args.fixture.resolve(strict=True).as_uri()
        else:
            parser.error("legacy packaging needs --fixture or --start-url")
        support_dir = None
        explicit_support_dir = None
        framework_source_receipt = args.framework_source_receipt
    else:
        build_path = args.build_receipt.resolve(strict=True)
        verified = verify_product_build(build_path)
        build = verified["build"]
        browser = verified["browser"]
        helper = verified["helper"]
        framework = verified["framework"]
        compile_path = verified["compile_path"]
        sdk_record = verified["cef_sdk"]
        build_record = {"path": str(build_path), "sha256": sha256(build_path)}
        executable_name = "crabscape"
        bundle_name = "CrabScape"
        start_url = args.start_url or "about:blank"
        fixture_path = None
        support_dir = args.support_dir.resolve() if args.support_dir else None
        explicit_support_dir = args.support_dir
        framework_source_receipt = None
        build_record = None

    app = args.output.absolute()
    if app.exists():
        parser.error("output already exists; use a new bundle path to preserve running builds")
    if framework.name != "Chromium Embedded Framework.framework":
        parser.error("--framework must identify the validated CEF framework directory")

    framework_receipt = None
    if legacy and args.reuse_framework_signature:
        if not framework_source_receipt:
            parser.error("signature reuse requires --framework-source-receipt")
        parent_path = framework_source_receipt.resolve(strict=True)
        parent = json.loads(parent_path.read_text(encoding="utf-8"))
        if (Path(parent["framework"]).resolve() != framework
                or parent["framework_binary_sha256"] != sha256(framework / "Chromium Embedded Framework")):
            parser.error("framework differs from its source package receipt")
        subprocess.run(["codesign", "--verify", "--strict", str(framework)], check=True)
        framework_receipt = {"path": str(parent_path), "sha256": sha256(parent_path)}

    compile_record = None
    if compile_path:
        compile_data = json.loads(compile_path.read_text(encoding="utf-8"))
        for relative, expected in compile_data["source_sha256"].items():
            if sha256(ROOT / relative) != expected:
                parser.error(f"source changed after compilation: {relative}")
        browser_name = "crabscape" if not legacy else "crab-rust-browser"
        for name, binary in ((browser_name, browser), ("crab-cef-helper", helper)):
            require_hash(binary, compile_data["binaries"][name], f"compiled binary {name}")
        compile_record = {"path": str(compile_path), "sha256": sha256(compile_path)}

    linkage = {
        "browser": check_linkage(browser, "browser"),
        "helper": check_linkage(helper, "helper"),
    }
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    frameworks = contents / "Frameworks"
    frameworks.mkdir()
    embedded_framework = frameworks / framework.name
    subprocess.run(["cp", "-cR", str(framework), str(embedded_framework)], check=True)
    if legacy and args.reuse_framework_signature:
        subprocess.run(["codesign", "--verify", "--strict", str(embedded_framework)], check=True)
    else:
        subprocess.run(["codesign", "--force", "--sign", "-", str(embedded_framework)], check=True)

    default_id = "com.chesterhillsolutions.crabscape" if not legacy else "com.chesterhillsolutions.crab-rust-browser"
    identifier = args.bundle_id or default_id
    browser_path = contents / "MacOS" / executable_name
    subprocess.run(["cp", "-c", str(browser), str(browser_path)], check=True)
    helper_bundle_name = "CrabScape Helper" if not legacy else "CrabRustBrowser Helper"
    helper_environment = {
        "CRAB_RUST_CEF_FRAMEWORK": str(embedded_framework),
        "CRAB_RUST_CEF_HELPER": str(frameworks / f"{helper_bundle_name}.app/Contents/MacOS/{helper_bundle_name}"),
    }
    if legacy:
        support_dir = app.parent / (app.stem + "-support")
        helper_environment["CRAB_RUST_SUPPORT"] = str(support_dir)
        helper_environment["CRAB_RUST_LOG"] = str(app.parent / (app.stem + ".log"))
    elif support_dir:
        helper_environment["CRAB_RUST_SUPPORT"] = str(support_dir)
    if not legacy and args.log_file:
        log_file = args.log_file.expanduser().absolute()
        log_file.parent.mkdir(parents=True, exist_ok=True)
        helper_environment["CRAB_RUST_LOG"] = str(log_file)
    if start_url != "about:blank":
        helper_environment["CRAB_RUST_URL"] = start_url
    if args.disposable:
        helper_environment["CRAB_RUST_DISPOSABLE"] = "1"
    if args.agent_read:
        helper_environment["CRAB_RUST_AGENT_READ"] = "1"
    if args.agent_journey:
        helper_environment["CRAB_RUST_AGENT_JOURNEY"] = "1"
    if args.profiles:
        helper_environment["CRAB_RUST_PROFILE_PREVIEW"] = "1"
    if args.private_profiles:
        helper_environment["CRAB_RUST_PRIVATE_PROFILE_PREVIEW"] = "1"
    if args.fake_media:
        helper_environment["CRAB_RUST_FAKE_MEDIA"] = "1"
    display_name = args.display_name or bundle_name
    write_plist(contents / "Info.plist", bundle_name, executable_name, identifier,
                environment=helper_environment, display_name=display_name)

    helper_records = {}
    for suffix, role in (("", "helper"), (" (Renderer)", "renderer"),
                         (" (GPU)", "gpu"), (" (Plugin)", "plugin"),
                         (" (Alerts)", "alerts")):
        name = helper_bundle_name + suffix
        bundle = frameworks / (name + ".app")
        executable_dir = bundle / "Contents/MacOS"
        executable_dir.mkdir(parents=True)
        executable = executable_dir / name
        subprocess.run(["cp", "-c", str(helper), str(executable)], check=True)
        write_plist(bundle / "Contents/Info.plist", name, name,
                    identifier + "." + role, helper=True)
        subprocess.run(["codesign", "--force", "--sign", "-", str(bundle)], check=True)
        helper_records[role] = {"path": str(executable), "sha256": sha256(executable)}

    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    package_sources = inputs_manifest()
    if package_sources != package_sources_before:
        raise ValueError("package/build sources changed while creating the app; discard this package")
    manifest = {
        "schema_version": 1,
        "scope": "Swift-free Rust app package; internal evaluation build",
        "app_path": str(app),
        "bundle_identifier": identifier,
        "display_name": display_name,
        "executable": executable_name,
        "start_url": start_url,
        "disposable_mock_keychain": args.disposable,
        "synthetic_media_devices": args.fake_media,
        "agent_read_preview": args.agent_read,
        "agent_journey_preview": args.agent_journey,
        "profile_preview": args.profiles,
        "private_profile_preview": args.private_profiles,
        "browser_sha256": sha256(browser_path),
        "browser_compile_sha256": sha256(browser),
        "helpers": helper_records,
        "framework": str(embedded_framework),
        "framework_sha256": sha256(embedded_framework / "Chromium Embedded Framework"),
        "cef_sdk": sdk_record if build else None,
        "build_receipt": build_record,
        "framework_source_receipt": framework_receipt,
        "linkage": linkage,
        "support_dir_override": str(support_dir) if explicit_support_dir else None,
        "log_file": str(args.log_file.expanduser().absolute()) if not legacy and args.log_file else None,
        "compile_receipt": compile_record,
        "sources": package_sources,
    }
    receipt = app.parent / (app.stem + "-build.json")
    receipt.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(receipt)


if __name__ == "__main__":
    try:
        main(legacy=False)
    except (KeyError, OSError, ValueError, json.JSONDecodeError,
            subprocess.CalledProcessError) as error:
        raise SystemExit(f"package failed: {error}") from error
