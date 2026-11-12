#!/usr/bin/env python3
"""Create or verify the isolated CEF 150/Rune evaluation workspace."""

from __future__ import annotations

import hashlib
import argparse
import json
import os
import re
import shutil
import subprocess
from pathlib import Path


SCRIPT = Path(__file__).resolve()
SPIKE = SCRIPT.parent
REPO = SPIKE.parents[1]
EVALUATION = SPIKE / ".cache/cef150-evaluation"
WORKSPACE = EVALUATION / "workspace"
VENDOR_SOURCE = REPO / "Vendor/CefSwift"
ARCHIVE_NAME = (
    "cef_binary_150.0.9+g81b0088+chromium-150.0.7871.46_"
    "macosarm64_minimal.tar.bz2"
)
ARCHIVE = EVALUATION / "downloads" / ARCHIVE_NAME
EXTRACTED = EVALUATION / "extracted" / ARCHIVE_NAME.removesuffix(".tar.bz2")
EXPECTED = {
    "cef": "150.0.9+g81b0088+chromium-150.0.7871.46",
    "chromium": "150.0.7871.46",
    "archive_size": 124_475_076,
    "archive_sha1": "58fdb066135cd8eb5ed072f73d2968f9057ef7a9",
    "archive_sha256": "9213ce42550a18a6c4983d9dfd6c389cda88fbb204912441e441c31c9e052d71",
    "framework_sha256": "390c7634be18277566fbc44c9d2dd201507c05a7a4a75b17972fb8a9de38447c",
    "api_version": 14800,
    "mac_api_hash": "c4a25b0e7f0beb51b9f5db9fb75904d11dd856a1",
}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha1(path: Path) -> str:
    digest = hashlib.sha1()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def candidate_manifest() -> dict:
    return {
        "cef": EXPECTED["cef"],
        "chromium": EXPECTED["chromium"],
        "channel": "stable",
        "platforms": {
            "macosarm64": {
                "minimal": {
                    "name": ARCHIVE_NAME,
                    "sha1": EXPECTED["archive_sha1"],
                    "size": EXPECTED["archive_size"],
                }
            }
        },
    }


def validate_inputs() -> tuple[Path, Path, dict]:
    if not ARCHIVE.is_file():
        raise SystemExit(f"Verified CEF archive is missing: {ARCHIVE}")
    if ARCHIVE.stat().st_size != EXPECTED["archive_size"]:
        raise SystemExit("CEF 150 archive size differs from the pinned metadata")
    if sha1(ARCHIVE) != EXPECTED["archive_sha1"] or sha256(ARCHIVE) != EXPECTED["archive_sha256"]:
        raise SystemExit("CEF 150 archive checksum differs from the pinned metadata")

    include = EXTRACTED / "include"
    version_header = include / "cef_version.h"
    api_header = include / "cef_api_versions.h"
    framework = EXTRACTED / "Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
    for path in (version_header, api_header, framework):
        if not path.is_file():
            raise SystemExit(f"Extracted CEF input is missing: {path}")

    version_text = version_header.read_text(encoding="utf-8")
    match = re.search(r'^#define CEF_VERSION "([^"]+)"$', version_text, re.MULTILINE)
    if not match or match.group(1) != EXPECTED["cef"]:
        raise SystemExit("Extracted cef_version.h does not match the selected CEF 150 build")

    api_text = api_header.read_text(encoding="utf-8")
    version_values = {
        int(number): int(value)
        for number, value in re.findall(
            r"^#define CEF_API_VERSION_(\d+)\s+(\d+)\s*$", api_text, re.MULTILINE
        )
    }
    min_alias = re.search(r"^#define CEF_API_VERSION_MIN CEF_API_VERSION_(\d+)\s*$", api_text, re.MULTILINE)
    max_alias = re.search(r"^#define CEF_API_VERSION_LAST CEF_API_VERSION_(\d+)\s*$", api_text, re.MULTILINE)
    if not min_alias or not max_alias:
        raise SystemExit("Could not resolve the CEF API version range from the candidate headers")
    minimum = version_values.get(int(min_alias.group(1)))
    maximum = version_values.get(int(max_alias.group(1)))
    if minimum is None or maximum is None or not minimum <= EXPECTED["api_version"] <= maximum:
        raise SystemExit("CEF 150 headers do not advertise stable API 14800 compatibility")

    api_block = re.search(
        r"#define CEF_API_VERSION_14800 14800(?P<body>.*?)(?=\n// Added|\Z)",
        api_text,
        re.DOTALL,
    )
    if not api_block:
        raise SystemExit("CEF 150 headers omit the API 14800 definition")
    mac_hash = re.search(
        r"#elif defined\(OS_MAC\)\s*#define CEF_API_HASH_14800 \"([0-9a-f]+)\"",
        api_block.group("body"),
    )
    if not mac_hash or mac_hash.group(1) != EXPECTED["mac_api_hash"]:
        raise SystemExit("CEF 150 API 14800 macOS hash does not match CefSwift's stable API pin")

    framework_hash = sha256(framework)
    if framework_hash != EXPECTED["framework_sha256"]:
        raise SystemExit("Extracted CEF framework hash differs from the actual-dlopen check")
    return include, framework, {
        "cef_version": match.group(1),
        "api_version_min": minimum,
        "api_version_last": maximum,
        "api_14800_mac_hash": mac_hash.group(1),
        "framework_sha256": framework_hash,
    }


def copy_prototype_workspace() -> None:
    if WORKSPACE.exists():
        raise SystemExit(
            f"Refusing to replace existing workspace: {WORKSPACE}\n"
            "Inspect or remove only this evaluation workspace before recreating it."
        )

    WORKSPACE.mkdir(parents=True)
    (WORKSPACE / "Vendor").mkdir()
    (WORKSPACE / "spike").mkdir()

    shutil.copytree(
        VENDOR_SOURCE,
        WORKSPACE / "Vendor/CefSwift",
        ignore=shutil.ignore_patterns(".build", ".cache", ".cef", ".git", ".swiftpm"),
    )

    copied_spike = WORKSPACE / "spike/rune-cef"
    copied_spike.mkdir(parents=True)
    copy_prototype_sources(copied_spike)

    # Use the checked-in patch inside the isolated mini-repository only.
    subprocess.run(["git", "init", "--quiet", str(WORKSPACE)], check=True)
    patch = SPIKE / "patches/cef-auth-io-thread.patch"
    auth_callback_source = WORKSPACE / "Vendor/CefSwift/Sources/CefKit/BrowserClient.swift"
    if patch.is_file() and "handler.pointee.get_auth_credentials = { @Sendable" not in auth_callback_source.read_text(encoding="utf-8"):
        # The patch paths are rooted at Vendor/CefSwift in the repo. Stripping
        # those three components makes them relative to the copied wrapper.
        subprocess.run(
            ["/usr/bin/patch", "--batch", "--forward", "-p3", "-i", str(patch)],
            cwd=WORKSPACE / "Vendor/CefSwift",
            check=True,
            stdout=subprocess.DEVNULL,
        )


def copy_prototype_sources(copied_spike: Path) -> None:
    """Copy only canonical prototype source paths, never generated output trees."""
    # Keep the prototype's local relative paths intact while leaving all build,
    # download, app, and browser-profile outputs out of the source snapshot.
    for path in SPIKE.iterdir():
        if path.name in {".cache", "target", "__pycache__", ".DS_Store"}:
            continue
        if path.is_dir():
            if path.name in {"src", "native", "patches"}:
                target = copied_spike / path.name
                if target.exists():
                    shutil.rmtree(target)
                shutil.copytree(path, target)
        elif path.suffix in {".py", ".html", ".md", ".json"} or path.name in {
            "Cargo.toml", "Cargo.lock", "build.rs", "run.sh", ".gitignore"
        }:
            shutil.copy2(path, copied_spike / path.name)

    source_host = SPIKE / "cef-host"
    target_host = copied_spike / "cef-host"
    target_host.mkdir(exist_ok=True)
    shutil.copy2(source_host / "Package.swift", target_host / "Package.swift")
    for name in ("Sources", "Tests"):
        target = target_host / name
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(source_host / name, target)
    if (source_host / ".gitignore").is_file():
        shutil.copy2(source_host / ".gitignore", target_host / ".gitignore")


def refresh_prototype_sources() -> None:
    copied_spike = WORKSPACE / "spike/rune-cef"
    if not copied_spike.is_dir():
        raise SystemExit("Existing evaluation workspace is incomplete; refusing source refresh")
    copy_prototype_sources(copied_spike)


def configure_candidate(include: Path) -> None:
    cloned_vendor = WORKSPACE / "Vendor/CefSwift"
    header_parent = cloned_vendor / "Sources/CCef/include/include"
    if header_parent.exists():
        shutil.rmtree(header_parent)
    shutil.copytree(include, header_parent)

    config = (cloned_vendor / "Sources/CCef/include/ccef_config.h").read_text(encoding="utf-8")
    required_config = (
        "#define CEF_API_VERSION 14800",
        '#define CCEF_EXPECTED_API_HASH_PLATFORM "' + EXPECTED["mac_api_hash"] + '"',
        "#define CCEF_API_VERSION_VALUE 14800",
    )
    if not all(line in config for line in required_config):
        raise SystemExit("Copied CefSwift config is not pinned to matching stable API 14800")

    browser_client = (cloned_vendor / "Sources/CefKit/BrowserClient.swift").read_text(encoding="utf-8")
    if "handler.pointee.get_auth_credentials = { @Sendable" not in browser_client:
        raise SystemExit("Isolated CefSwift wrapper is missing the IO-thread auth callback fix")

    manifest_path = cloned_vendor / "CEF_VERSION.json"
    manifest_path.write_text(json.dumps(candidate_manifest(), indent=2, sort_keys=True) + "\n", encoding="utf-8")


def include_file_hashes(root: Path) -> dict[str, str]:
    return {
        path.relative_to(root).as_posix(): sha256(path)
        for path in sorted(root.rglob("*"))
        if path.is_file()
    }


def verify_include_tree(actual: Path, expected: Path) -> dict[str, str]:
    actual_hashes = include_file_hashes(actual)
    expected_hashes = include_file_hashes(expected)
    if actual_hashes != expected_hashes:
        missing = sorted(expected_hashes.keys() - actual_hashes.keys())
        extra = sorted(actual_hashes.keys() - expected_hashes.keys())
        changed = sorted(
            path for path in actual_hashes.keys() & expected_hashes.keys()
            if actual_hashes[path] != expected_hashes[path]
        )
        raise SystemExit(
            "Existing workspace CEF include tree differs from the verified archive: "
            f"missing={missing[:4]}, extra={extra[:4]}, changed={changed[:4]}"
        )
    return actual_hashes


def verify_auth_callback_fix() -> None:
    patch = SPIKE / "patches/cef-auth-io-thread.patch"
    browser_client = WORKSPACE / "Vendor/CefSwift/Sources/CefKit/BrowserClient.swift"
    source = browser_client.read_text(encoding="utf-8")
    required = (
        "handler.pointee.get_auth_credentials = { @Sendable",
        "let safeHandlerSelf = CefUnsafeSendable(handlerSelf)",
        "safeHandlerSelf.value.map(UnsafeMutableRawPointer.init)",
    )
    if not all(marker in source for marker in required):
        raise SystemExit("Existing workspace is missing part of the IO-thread auth callback fix")
    result = subprocess.run(
        ["git", "-C", str(WORKSPACE), "apply", "--reverse", "--check", str(patch)],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise SystemExit("Existing workspace auth callback source no longer matches the recorded patch")


def verify_existing_workspace(include: Path) -> dict[str, str]:
    cloned_vendor = WORKSPACE / "Vendor/CefSwift"
    copied_spike = WORKSPACE / "spike/rune-cef"
    if not (cloned_vendor / "Sources/CCef/include/include/cef_api_versions.h").is_file():
        raise SystemExit("Existing evaluation workspace is incomplete; refusing to replace it")
    if not (copied_spike / "cef-host/Package.swift").is_file():
        raise SystemExit("Existing evaluation workspace is incomplete; refusing to replace it")

    archive_link = copied_spike / "cef-host/.cef/downloads" / ARCHIVE_NAME
    try:
        archive_matches = archive_link.is_file() and archive_link.samefile(ARCHIVE)
    except OSError:
        archive_matches = False
    if not archive_matches:
        raise SystemExit("Existing workspace archive link does not resolve to the verified CEF archive")

    headers = cloned_vendor / "Sources/CCef/include/include"
    header_hashes = verify_include_tree(headers, include)
    manifest = json.loads((cloned_vendor / "CEF_VERSION.json").read_text(encoding="utf-8"))
    if manifest != candidate_manifest():
        raise SystemExit("Existing workspace manifest differs from the pinned CEF 150 candidate")

    config = (cloned_vendor / "Sources/CCef/include/ccef_config.h").read_text(encoding="utf-8")
    required_config = (
        "#define CEF_API_VERSION 14800",
        '#define CCEF_EXPECTED_API_HASH_PLATFORM "' + EXPECTED["mac_api_hash"] + '"',
        "#define CCEF_API_VERSION_VALUE 14800",
    )
    if not all(line in config for line in required_config):
        raise SystemExit("Existing workspace is not using the verified stable API 14800 config")

    verify_auth_callback_fix()
    return header_hashes


def attach_reusable_inputs() -> None:
    source_cache = SPIKE / ".cache"
    isolated_cache = WORKSPACE / "spike/rune-cef/.cache"
    isolated_cache.mkdir(parents=True, exist_ok=True)
    for name in ("cargo", "rustup", "rune"):
        source = source_cache / name
        destination = isolated_cache / name
        if source.exists() and not destination.exists():
            destination.symlink_to(source, target_is_directory=True)

    source_target = SPIKE / "target"
    target = WORKSPACE / "spike/rune-cef/target"
    if source_target.exists() and not target.exists():
        try:
            subprocess.run(["/bin/cp", "-cR", str(source_target), str(target)], check=True)
        except (OSError, subprocess.CalledProcessError):
            if target.exists():
                shutil.rmtree(target)
            shutil.copytree(source_target, target, symlinks=True)

    workspace_host_cache = WORKSPACE / "spike/rune-cef/cef-host/.cef/downloads"
    workspace_host_cache.mkdir(parents=True, exist_ok=True)
    archive_link = workspace_host_cache / ARCHIVE_NAME
    if not archive_link.exists():
        archive_link.symlink_to(ARCHIVE)


def workspace_hashes() -> dict[str, str]:
    result: dict[str, str] = {}
    ignored = {".build", ".cache", ".cef", "target", ".git", ".swiftpm"}
    for base in (WORKSPACE / "Vendor/CefSwift", WORKSPACE / "spike/rune-cef"):
        for directory, child_dirs, filenames in os.walk(base):
            child_dirs[:] = sorted(name for name in child_dirs if name not in ignored)
            for filename in sorted(filenames):
                path = Path(directory) / filename
                if path.is_symlink() or not path.is_file():
                    continue
                result[path.relative_to(WORKSPACE).as_posix()] = sha256(path)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--refresh-sources",
        action="store_true",
        help="Refresh canonical prototype sources in the existing clone; candidate must be stopped and rebuilt afterward.",
    )
    args = parser.parse_args()
    include, framework, api = validate_inputs()
    copied_header_hashes = None
    if not WORKSPACE.exists():
        copy_prototype_workspace()
        configure_candidate(include)
        attach_reusable_inputs()
    else:
        # Parent-created workspaces are accepted only when the key isolation
        # invariants match. This path is read-only with respect to workspace.
        copied_header_hashes = verify_existing_workspace(include)
        if args.refresh_sources:
            refresh_prototype_sources()

    framework_check_path = EVALUATION / "framework-api-check.json"
    framework_check = None
    if framework_check_path.is_file():
        framework_check = json.loads(framework_check_path.read_text(encoding="utf-8"))
        if (
            not framework_check.get("passed")
            or framework_check.get("api_version") != EXPECTED["api_version"]
            or framework_check.get("mac_api_hash") != EXPECTED["mac_api_hash"]
            or framework_check.get("framework_binary_sha256") != api["framework_sha256"]
            or framework_check.get("browser_runtime_initialized")
            or framework_check.get("ui_validated")
        ):
            raise SystemExit("Saved CEF 150 API proof differs from this archive or has an unexpected scope")

    preparation = {
        "schema": 1,
        "workspace": str(WORKSPACE),
        "candidate": candidate_manifest(),
        "archive": {
            "path": str(ARCHIVE),
            "size": ARCHIVE.stat().st_size,
            "sha1": sha1(ARCHIVE),
            "sha256": sha256(ARCHIVE),
        },
        "framework": api,
        "framework_api_check_sha256": sha256(framework_check_path) if framework_check_path.is_file() else None,
        "stable_api": {
            "version": EXPECTED["api_version"],
            "mac_hash": EXPECTED["mac_api_hash"],
            "candidate_min": api["api_version_min"],
            "candidate_last": api["api_version_last"],
        },
        "wrapper_auth_callback_patch_sha256": sha256(SPIKE / "patches/cef-auth-io-thread.patch"),
        "source_wrapper_auth_callback_sha256": sha256(
            WORKSPACE / "Vendor/CefSwift/Sources/CefKit/BrowserClient.swift"
        ),
        "workspace_sources": workspace_hashes(),
        "cef_include_files": copied_header_hashes,
        "production_vendor_modified": False,
        "ui_validated": False,
    }
    record = EVALUATION / "preparation.json"
    record.write_text(json.dumps(preparation, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(record)


if __name__ == "__main__":
    main()
