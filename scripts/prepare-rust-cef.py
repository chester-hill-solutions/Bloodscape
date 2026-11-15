#!/usr/bin/env python3
"""Fetch or verify the pinned macOS arm64 CEF SDK for the Rust application."""

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import posixpath
import re
import subprocess
import tarfile
import tempfile
from urllib.parse import quote


ROOT = Path(__file__).resolve().parents[1]
VERSION = "150.0.9+g81b0088+chromium-150.0.7871.46"
SDK_NAME = f"cef_binary_{VERSION}_macosarm64_minimal"
ARCHIVE_NAME = SDK_NAME + ".tar.bz2"
ARCHIVE_SHA256 = "9213ce42550a18a6c4983d9dfd6c389cda88fbb204912441e441c31c9e052d71"
FRAMEWORK_SHA256 = "390c7634be18277566fbc44c9d2dd201507c05a7a4a75b17972fb8a9de38447c"
API_HASH = "c4a25b0e7f0beb51b9f5db9fb75904d11dd856a1"
URL = "https://cef-builds.spotifycdn.com/" + quote(ARCHIVE_NAME)


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_archive(path):
    if sha256(path) != ARCHIVE_SHA256:
        raise ValueError("CEF archive differs from the pinned SHA-256")


def verify_sdk(sdk):
    sdk = Path(sdk).resolve(strict=True)
    framework = sdk / "Release/Chromium Embedded Framework.framework"
    version = (sdk / "include/cef_version.h").read_text()
    if not re.search(r'^#define CEF_VERSION "' + re.escape(VERSION) + r'"$', version, re.M):
        raise ValueError("CEF version header differs from the pinned SDK")
    api = (sdk / "include/cef_api_versions.h").read_text()
    if not re.search(r'#elif defined\(OS_MAC\)\s*#define CEF_API_HASH_14800 "' + API_HASH + '"', api):
        raise ValueError("CEF headers do not match the pinned macOS API 14800 hash")
    if sha256(framework / "Chromium Embedded Framework") != FRAMEWORK_SHA256:
        raise ValueError("CEF framework differs from the pinned unsigned SDK")
    return {"schema_version": 1, "cef_version": VERSION, "api_version": 14800,
            "mac_api_hash": API_HASH, "sdk": str(sdk), "framework": str(framework),
            "framework_sha256": FRAMEWORK_SHA256, "archive_sha256": ARCHIVE_SHA256}


def safe_members(archive):
    """Permit SDK symlinks while refusing paths/links outside the staging root."""
    members = archive.getmembers()
    links = {PurePosixPath(member.name) for member in members if member.issym() or member.islnk()}
    for member in members:
        name = PurePosixPath(member.name)
        if name.is_absolute() or ".." in name.parts:
            raise ValueError("CEF archive contains an unsafe path")
        if any(parent in links for parent in name.parents):
            raise ValueError("CEF archive writes through a link")
        if not (member.isfile() or member.isdir() or member.issym() or member.islnk()):
            raise ValueError("CEF archive contains a special file")
        if member.issym() or member.islnk():
            target = member.linkname
            if member.issym():
                target = posixpath.join(str(name.parent), target)
            target = posixpath.normpath(target)
            if target.startswith("/") or target == ".." or target.startswith("../"):
                raise ValueError("CEF archive contains an unsafe link")
            if member.islnk() and any(parent in links for parent in PurePosixPath(target).parents):
                raise ValueError("CEF archive hard link traverses a link")
    return members


def prepare(cache, archive=None):
    cache = Path(cache).resolve()
    sdk = cache / SDK_NAME
    if sdk.exists():
        return verify_sdk(sdk)
    cache.mkdir(parents=True, exist_ok=True)
    if archive is None:
        archive = cache / ARCHIVE_NAME
        if not archive.exists():
            # A failed download never becomes a reusable cache entry.
            with tempfile.TemporaryDirectory(prefix="download-", dir=cache) as staging:
                downloaded = Path(staging) / ARCHIVE_NAME
                # macOS curl uses the system trust store, including on Python
                # installations without their own certificate bundle.
                subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error",
                                "--proto", "=https", "--proto-redir", "=https",
                                "--connect-timeout", "30", "--max-time", "600",
                                "--output", str(downloaded), URL], check=True)
                verify_archive(downloaded)
                downloaded.rename(archive)
    archive = Path(archive).resolve(strict=True)
    verify_archive(archive)
    with tempfile.TemporaryDirectory(prefix="extract-", dir=cache) as staging:
        with tarfile.open(archive, "r:bz2") as stream:
            stream.extractall(staging, members=safe_members(stream))
        staged_sdk = Path(staging) / SDK_NAME
        verify_sdk(staged_sdk)
        staged_sdk.rename(sdk)
    return verify_sdk(sdk)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache-dir", type=Path, default=ROOT / ".cache/crab-rust/cef")
    inputs = parser.add_mutually_exclusive_group()
    inputs.add_argument("--archive", type=Path, help="verify/extract an already downloaded pinned archive")
    inputs.add_argument("--sdk", type=Path, help="verify an existing unsigned pinned SDK without copying it")
    args = parser.parse_args()
    try:
        result = verify_sdk(args.sdk) if args.sdk else prepare(args.cache_dir, args.archive)
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"CEF preparation failed: {error}\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
