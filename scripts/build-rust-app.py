#!/usr/bin/env python3
"""Build CrabScape and its CEF helper from the locked Rust workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
TOOLCHAIN = "1.99.1"
BUILD_DIR = ROOT / ".cache/crab-rust"
DEFAULT_CEF_CACHE = BUILD_DIR / "cef"


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def source_inputs():
    suffixes = {".rs", ".toml", ".lock", ".h", ".py", ".json", ".html"}
    files = [path for path in (ROOT / "rust").rglob("*")
             if path.is_file() and path.suffix in suffixes]
    files += [ROOT / "scripts" / name for name in
              ("build-rust-app.py", "package-rust-app.py", "prepare-rust-cef.py",
               "test_package_rust_app.py", "test_prepare_rust_cef.py")]
    return {
        path.relative_to(ROOT).as_posix(): sha256(path)
        for path in sorted(set(files))
        if not ({"target", ".cache", "__pycache__"} & set(path.parts))
    }


def run(command, env):
    print("+", " ".join(str(part) for part in command), flush=True)
    subprocess.run(command, cwd=ROOT, env=env, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=("release", "dev"), default="release")
    parser.add_argument("--target-dir", type=Path,
                        help="Cargo target directory (defaults to rust/target)")
    parser.add_argument("--cef-sdk", type=Path,
                        help="verify an already extracted pinned CEF SDK")
    parser.add_argument("--cef-cache-dir", type=Path, default=DEFAULT_CEF_CACHE,
                        help="download/extract cache used when --cef-sdk is omitted")
    parser.add_argument("--receipt", type=Path, default=BUILD_DIR / "build.json")
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("CrabScape currently builds only on macOS arm64")

    prepare_script = ROOT / "scripts/prepare-rust-cef.py"
    prepare_command = [sys.executable, str(prepare_script)]
    if args.cef_sdk:
        prepare_command += ["--sdk", str(args.cef_sdk)]
    else:
        prepare_command += ["--cache-dir", str(args.cef_cache_dir)]
    sdk = json.loads(subprocess.check_output(prepare_command, cwd=ROOT, text=True))

    target_dir = (args.target_dir or Path(os.environ.get("CARGO_TARGET_DIR", ROOT / "rust/target"))).resolve()
    env = os.environ.copy()
    env["CARGO_TARGET_DIR"] = str(target_dir)
    cargo = env.get("CARGO", "cargo")
    commands = [
        [cargo, f"+{TOOLCHAIN}", "build", "--manifest-path", "rust/Cargo.toml",
         "--locked", "--profile", args.profile, "-p", "crab-app", "--bin", "crabscape"],
        [cargo, f"+{TOOLCHAIN}", "build", "--manifest-path", "rust/Cargo.toml",
         "--locked", "--profile", args.profile, "-p", "crab-cef", "--features", "native-host",
         "--bin", "crab-cef-helper"],
    ]
    before = source_inputs()
    for command in commands:
        run(command, env)
    after = source_inputs()
    if before != after:
        raise SystemExit("Rust/build sources changed during compilation; discard this receipt and rebuild")

    binary_dir = target_dir / ("debug" if args.profile == "dev" else args.profile)
    browser = binary_dir / "crabscape"
    helper = binary_dir / "crab-cef-helper"
    for path in (browser, helper):
        if not path.is_file():
            raise SystemExit(f"Cargo did not produce expected app artifact: {path}")

    receipt = args.receipt if args.receipt.is_absolute() else ROOT / args.receipt
    receipt.parent.mkdir(parents=True, exist_ok=True)
    compile_receipt = receipt.with_name(receipt.stem + "-compile.json")
    compile_data = {
        "schema_version": 1,
        "toolchain": TOOLCHAIN,
        "profile": args.profile,
        "source_sha256": after,
        "binaries": {
            "crabscape": sha256(browser),
            "crab-cef-helper": sha256(helper),
        },
        "commands": commands,
    }
    write_json_atomic(compile_receipt, compile_data)
    build_data = {
        "schema_version": 1,
        "scope": "Swift-free CrabScape Rust product build",
        "profile": args.profile,
        "toolchain": TOOLCHAIN,
        "target_dir": str(target_dir),
        "binaries": {
            "crabscape": {"path": str(browser), "sha256": sha256(browser)},
            "crab-cef-helper": {"path": str(helper), "sha256": sha256(helper)},
        },
        "cef_sdk": sdk,
        "compile_receipt": {
            "path": str(compile_receipt),
            "sha256": sha256(compile_receipt),
        },
        "source_sha256": after,
    }
    write_json_atomic(receipt, build_data)
    print(receipt)


def write_json_atomic(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent,
                                     prefix=path.name + ".", suffix=".tmp", delete=False) as stream:
        temp = Path(stream.name)
        json.dump(value, stream, indent=2)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    temp.replace(path)


if __name__ == "__main__":
    try:
        main()
    except (OSError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"build failed: {error}") from error
