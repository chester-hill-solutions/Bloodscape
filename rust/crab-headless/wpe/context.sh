#!/bin/sh
# Create a source-only input for the optional WPE build. No git, Cargo home,
# browser profiles, or unrelated desktop dependencies enter the Docker build.
set -eu
dest=${1:?pass an absolute new directory outside the checkout}
case "$dest" in /*) ;; *) exit 2;; esac
cd "$(dirname "$0")/../.."
mkdir -m 700 "$dest"
for crate in crab-agent crab-state crab-protocol crab-browser-core crab-headless crab-mcp; do
    mkdir "$dest/$crate"
    cp "$crate/Cargo.toml" "$dest/$crate/"
    cp -R "$crate/src" "$dest/$crate/"
done
mkdir -p "$dest/crab-state/tests/fixtures"
cp crab-state/tests/fixtures/workspace-v7-swift-encoded.json "$dest/crab-state/tests/fixtures/"
cp crab-browser-core/build.rs "$dest/crab-browser-core/"
cp -R crab-agent/tests "$dest/crab-agent/"
cp -R crab-mcp/tests "$dest/crab-mcp/"
cp crab-headless/test-wpe.py "$dest/crab-headless/"
cp -R crab-headless/wpe "$dest/"
cp Cargo.lock "$dest/upstream.lock"
cd "$dest"
cat >Cargo.toml <<'WORKSPACE'
[workspace]
resolver = "2"
members = ["crab-agent", "crab-state", "crab-protocol", "crab-browser-core", "crab-headless", "crab-mcp"]
[profile.dev]
debug = 0
incremental = false
WORKSPACE
cp upstream.lock Cargo.lock
cargo metadata --offline --format-version 1 >/dev/null
uv run --offline --no-project --python '>=3.11' python -B - <<'PY'
import hashlib, pathlib, tomllib
def registry(lock):
    entries = tomllib.loads(pathlib.Path(lock).read_text())["package"]
    return {(p["name"], p["version"], p["source"], p.get("checksum")) for p in entries if "source" in p}
deps = registry("Cargo.lock")
if not deps <= registry("upstream.lock") or any(not d[3] for d in deps):
    raise SystemExit("dependency differs from rust/Cargo.lock")
print(f"{len(deps)} registry packages checked against rust/Cargo.lock")
with open("SOURCE.sha256", "x") as manifest:
    for path in sorted(pathlib.Path(".").rglob("*")):
        if path.is_symlink():
            raise SystemExit(f"unexpected symlink: {path}")
        if path.is_file() and path.name != "SOURCE.sha256":
            print(hashlib.sha256(path.read_bytes()).hexdigest(), path, sep="  ", file=manifest)
PY
# Keep crate sources outside testbox's dependency-directory filters.
mkdir .cargo
cargo vendor --locked --offline --versioned-dirs vendor >.cargo/config.toml
tar -czf deps.tar.gz vendor .cargo/config.toml
rm -r vendor .cargo
