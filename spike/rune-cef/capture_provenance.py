#!/usr/bin/env python3
"""Record the exact local inputs and binaries used by the Rune/CEF spike."""

import argparse
import hashlib
import json
import os
import pathlib
import tempfile


ROOT = pathlib.Path(__file__).resolve().parent
REPO = ROOT.parents[1]


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def source_paths(root: pathlib.Path = ROOT) -> tuple[list[pathlib.Path], list[pathlib.Path]]:
    repo = root.parents[1]
    compiled = [
        root / "src/main.rs",
        root / "build.rs",
        root / "Cargo.toml",
        root / "Cargo.lock",
        root / "run.sh",
        root / "patches/cef-auth-io-thread.patch",
        root / "cef-host/Package.swift",
        repo / "Vendor/CefSwift/Package.swift",
        repo / "Vendor/CefSwift/CEF_VERSION.json",
    ]
    for base in (root / "cef-host/Sources", repo / "Vendor/CefSwift/Sources"):
        compiled.extend(
            path for path in base.rglob("*")
            if path.is_file() and path.suffix in {".swift", ".m", ".mm", ".c", ".h", ".inc"}
        )
    runtime = [
        root / "fixture.html",
        root / "navigation-fixture.html",
        root / "beforeunload-fixture.html",
        root / "capabilities-fixture.html",
        root / "fixture_server.py",
        root / "verify.py",
        root / "verify-navigation.py",
        root / "verify-close.py",
        root / "verify-auth.py",
        root / "verify-tabs.py",
        root / "verify-windows.py",
    ]
    for path in (*compiled, *runtime):
        if not path.is_file():
            raise SystemExit(f"Missing provenance input: {path}")
    return sorted(set(compiled)), runtime


def relative_hashes(paths: list[pathlib.Path], repo: pathlib.Path = REPO) -> dict[str, str]:
    return {path.resolve().relative_to(repo.resolve()).as_posix(): sha256(path) for path in paths}


def compiled_source_sha256(root: pathlib.Path = ROOT) -> tuple[str, dict[str, str]]:
    repo = root.resolve().parents[1]
    compiled, _ = source_paths(root.resolve())
    source_files = relative_hashes(compiled, repo)
    source_digest = hashlib.sha256(
        json.dumps(source_files, sort_keys=True, separators=(",", ":")).encode("utf-8")
    ).hexdigest()
    return source_digest, source_files


def session_provenance(root: pathlib.Path, session: str) -> dict:
    """Validate one session's startup provenance against the built candidate."""
    root = root.resolve()
    lines = [line for line in session.splitlines() if line.startswith("RUNE_CEF_PROVENANCE ")]
    assert len(lines) == 1, f"Expected one RUNE_CEF_PROVENANCE record, found {len(lines)}"
    logged = json.loads(lines[0].removeprefix("RUNE_CEF_PROVENANCE "))
    manifest_path = root / ".cache/build-provenance.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert manifest.get("schema") == 1 and logged.get("schema") == 1, "Unsupported provenance schema"
    assert logged == manifest, "Session provenance differs from the build manifest"

    current_source_hash, _ = compiled_source_sha256(root)
    assert manifest.get("source_sha256") == current_source_hash, "Compiled sources changed since this build"
    executable = root / ".cache/CrabRuneProbe.app/Contents/MacOS/CrabRuneProbe"
    build_executable = root / "target/debug/crab-rune-bootstrap-spike"
    library = pathlib.Path(manifest.get("native_library_path", ""))
    assert library.is_absolute() and library.is_file(), "Native library path is missing or not absolute"
    assert manifest.get("binary_sha256") == sha256(executable), "Built executable changed since this build"
    assert manifest.get("build_binary_sha256") == sha256(build_executable), "Compiled build executable changed"
    assert manifest.get("native_library_sha256") == sha256(library), "Native library changed since this build"
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=pathlib.Path)
    parser.add_argument("--library", required=True, type=pathlib.Path)
    parser.add_argument("--output", required=True, type=pathlib.Path)
    parser.add_argument(
        "--repackage", action="store_true",
        help="refresh package/runtime hashes only if compiled artifacts still match the existing manifest",
    )
    args = parser.parse_args()

    executable = args.app.resolve() / "Contents/MacOS/CrabRuneProbe"
    build_executable = ROOT / "target/debug/crab-rune-bootstrap-spike"
    library = args.library.resolve()
    if not executable.is_file() or not build_executable.is_file() or not library.is_file():
        raise SystemExit("Built app executable or CrabRuneCEF dynamic library is missing")

    _, runtime = source_paths()
    source_digest, source_files = compiled_source_sha256()
    repo = ROOT.parents[1]
    output = args.output.resolve()
    runtime_hashes = relative_hashes(runtime, repo)
    build_hash = sha256(build_executable)
    library_hash = sha256(library)
    if args.repackage:
        if not output.is_file():
            raise SystemExit("Cannot repackage without an existing build-provenance.json; run build-cef first")
        previous = json.loads(output.read_text(encoding="utf-8"))
        invariant_fields = {
            "schema": 1,
            "source_sha256": source_digest,
            "source_files": source_files,
            "build_binary_sha256": build_hash,
            "native_library_sha256": library_hash,
            "native_library_path": str(library),
        }
        for field, value in invariant_fields.items():
            if previous.get(field) != value:
                raise SystemExit(
                    f"Cannot repackage: {field} changed; run build-cef for a fresh compiled provenance record"
                )
        # Packaging controls can change the signed app bytes. Keep the verified
        # compiled proof and refresh only the app and runtime input hashes.
        document = {
            **previous,
            "runtime_source_sha256": runtime_hashes,
            "binary_sha256": sha256(executable),
        }
    else:
        document = {
            "schema": 1,
            "source_sha256": source_digest,
            "source_files": source_files,
            "runtime_source_sha256": runtime_hashes,
            "binary_sha256": sha256(executable),
            "build_binary_sha256": build_hash,
            "native_library_sha256": library_hash,
            "native_library_path": str(library),
        }

    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=f".{output.name}.", dir=output.parent)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(document, stream, indent=2, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, output)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print(output)


if __name__ == "__main__":
    main()
