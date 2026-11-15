#!/usr/bin/env python3
"""Compatibility entry point for the shared Rust app packager."""

import importlib.util
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SHARED = ROOT / "scripts/package-rust-app.py"
spec = importlib.util.spec_from_file_location("crab_package_rust_app", SHARED)
if spec is None or spec.loader is None:
    raise SystemExit(f"Could not load shared package command: {SHARED}")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


if __name__ == "__main__":
    module.main(legacy=True)
